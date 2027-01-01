# frozen_string_literal: true

require 'open3'
require 'digest'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'net/http'
require 'openssl'
require 'timeout'
require_relative 'rubygems'
require_relative 'config'
require_relative 'recorder'
require_relative '../router/catalog'

module Citri
  module Dashboard
    # Manual update runner (info-update-release Task C): fetches the server-
    # owned gem list from RubyGems, compares each gem's local version + SHA-256
    # against the RubyGems target (Phase 17 B8-S1), skips gems already
    # identical (`unchanged`), installs the rest side by side via argv
    # `gem install` (no shell), and reports the contract hash. Never raises;
    # aborts on the first failing gem (earlier installs stay side by side; old
    # versions remain active). No ENV reads (no-env gate): the gem list comes
    # from the catalog conf, not the client.
    class Updater
      MAX_GEM_BYTES = 20 * 1024 * 1024
      BASE_GEMS = %w[citri-server citri].freeze

      VERSION_RE = /\A[0-9][0-9A-Za-z.-]*\z/
      SHA_RE = /\A\h{64}\z/

      # ponytail: flat per-gem budget — engine gems compile llama.cpp from
      # source on install (observed >180 s on cachyos, still running at the
      # kill). 900 s per gem, and UPDATE_TIMEOUT must outlive the whole list;
      # raise both together if a build ever needs more.
      INSTALL_TIMEOUT_S = 900

      # gem_install is the only writer of the process gem cache, so clearing
      # the loaded-spec cache after each install is enough to expose the
      # version just installed to the running process.
      def self.refresh_gem_cache
        Gem::Specification.reset
      rescue StandardError
        nil
      end

      INSTALL_LOG_TAIL_MAX = 2048

      def initialize(gems: nil, config_dir: nil, http_get: nil, install: nil, logger: nil, local_state: nil)
        @gems = gems                       # explicit list for tests; nil = default_gems
        @config_dir = config_dir           # nil = resolve via Config.load; false = no catalog
        @http_get = http_get || ->(url, max_bytes: nil) { RubyGems.get(url, max_bytes: max_bytes) }
        @install = install || method(:gem_install)
        @logger = logger
        # Local version+SHA probe (Phase 17 B8-S1). Callable contract:
        # ->(gem) { { version: String, sha: String(64 hex)|nil } | nil }.
        # Any raise (default or injected) is caught and treated as nil
        # (unknown -> install).
        @local_state = local_state || method(:local_state)
      end

      # Contract hash; never raises:
      #   success { ok: true, installed: [{gem:, version:}, ...], unchanged: [...]? }
      #     (`unchanged` present only when non-empty)
      #   failure { ok: false, installed: [...], failed: {gem:, code:, reason?, log?} }
      def update(on_step: nil)
        installed = []
        unchanged = []
        current_gem = nil
        Dir.mktmpdir do |dir|
          (@gems || default_gems).uniq.each do |gem|
            current_gem = gem
            gem_started = monotonic_ms
            emit_step(on_step, gem, 'fetching', nil)
            code, version, sha, bytes, reason = fetch_metadata(gem)
            unless code.nil?
              emit_step(on_step, gem, 'failed', failed_detail(code, reason))
              log_outcome(gem: gem, version: nil, outcome: 'failed',
                          code: code, duration_ms: monotonic_ms - gem_started)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: code, reason: reason } }
            end

            # B8-S1: compare local version + cached .gem SHA-256 against the
            # RubyGems target before downloading anything. `same` skips the
            # download and the install entirely (no .gem HTTP request).
            verdict, detail = compare_local(safe_local_state(gem), version, sha)
            emit_step(on_step, gem, 'verifying', detail)
            if verdict == 'same'
              emit_step(on_step, gem, 'unchanged', version)
              log_outcome(gem: gem, version: version, outcome: 'unchanged',
                          duration_ms: monotonic_ms - gem_started)
              unchanged << { gem: gem, version: version }
              next
            end

            code, bytes, reason = download_gem(gem, version)
            unless code.nil?
              emit_step(on_step, gem, 'failed', failed_detail(code, reason))
              log_outcome(gem: gem, version: version, outcome: 'failed',
                          code: code, duration_ms: monotonic_ms - gem_started)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: code, reason: reason } }
            end

            unless Digest::SHA256.hexdigest(bytes).casecmp?(sha)
              emit_step(on_step, gem, 'failed', 'checksum_mismatch')
              log_outcome(gem: gem, version: version, outcome: 'failed',
                          code: 'checksum_mismatch', duration_ms: monotonic_ms - gem_started)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'checksum_mismatch' } }
            end

            path = File.join(dir, "#{gem}-#{version}.gem")
            begin
              File.write(path, bytes)
              File.chmod(0o600, path)
              emit_step(on_step, gem, 'installing', version)
              ok, err = @install.call(path)
            rescue StandardError
              emit_step(on_step, gem, 'failed', 'install_failed')
              log_outcome(gem: gem, version: version, outcome: 'failed',
                          code: 'install_failed', duration_ms: monotonic_ms - gem_started)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'install_failed' } }
            end
            unless ok
              emit_step(on_step, gem, 'failed', 'install_failed')
              log_outcome(gem: gem, version: version, outcome: 'failed',
                          code: 'install_failed', duration_ms: monotonic_ms - gem_started,
                          tail: err)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'install_failed', log: err } }
            end
            self.class.refresh_gem_cache
            installed << { gem: gem, version: version }
            emit_step(on_step, gem, 'ready', version)
            log_outcome(gem: gem, version: version, outcome: 'installed',
                        duration_ms: monotonic_ms - gem_started)
          end
        end
        result = { ok: true, installed: installed }
        result[:unchanged] = unchanged unless unchanged.empty?
        result
      rescue StandardError => e
        reason = error_reason(e)
        emit_step(on_step, current_gem, 'failed', failed_detail('metadata_failed', reason))
        { ok: false, installed: installed,
          failed: { gem: current_gem, code: 'metadata_failed', reason: reason } }
      end

      # Server-owned, ordered, unique: base gems + catalog engine gems.
      def default_gems
        (BASE_GEMS + catalog_engine_gems).compact.uniq
      end

      # Catalog entries' engine gem names; any failure (no conf, bad conf) -> [].
      def catalog_engine_gems
        return [] if @config_dir == false
        return [] if @config_dir.nil? && !File.file?(Citri::Dashboard::Config.default_path)

        conf = @config_dir ? Citri::Dashboard::Config.load(@config_dir) : Citri::Dashboard::Config.load
        dir = Citri::Dashboard::Config.config_dir(conf)
        return [] unless dir

        Citri::Router::Catalog.discover(dir).filter_map { |_name, entry| Recorder.engine_gem_name(entry[:engine]) }
      rescue StandardError
        []
      end

      # argv-only gem install (no shell) under a pgroup timeout: TERM then KILL
      # the process group. Returns [success_bool, err_string <= INSTALL_LOG_TAIL_MAX].
      def gem_install(path)
        gem_cli = File.join(RbConfig::CONFIG['bindir'], 'gem')
        argv = if File.executable?(gem_cli)
                 [RbConfig.ruby, gem_cli, 'install', '--no-document', path]
               else
                 [RbConfig.ruby, '-S', 'gem', 'install', '--no-document', path]
               end
        stdout = +''
        stderr = +''
        exit_status = nil
        Open3.popen3(*argv, pgroup: true) do |_stdin, out, err, wait_thr|
          _stdin.close
          readers = [
            Thread.new { stdout << out.read },
            Thread.new { stderr << err.read }
          ]
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + INSTALL_TIMEOUT_S
          # wait_thr.join returns the Thread, not a Process::Status: poll
          # liveness with join(0.1) and only harvest the status via .value.
          loop do
            break if wait_thr.join(0.1)
            break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          end
          unless wait_thr.join(0) # non-blocking: still running past the deadline
            # Only on timeout: TERM the process group, give it a grace period,
            # then KILL the group. (A still-running install is never signalled
            # before the deadline.)
            signal_group(wait_thr.pid, 'TERM')
            signal_group(wait_thr.pid, 'KILL') unless wait_thr.join(5)
          end
          exit_status = wait_thr.value.exitstatus
          readers.each { |t| t.join(1) }
        end
        ok = exit_status == 0
        err = stderr.to_s
        tail = err.bytesize > INSTALL_LOG_TAIL_MAX ? err.byteslice(-INSTALL_LOG_TAIL_MAX..) : err
        [ok, tail.scrub]
      rescue StandardError => e
        msg = "#{e.class}: #{e.message}"
        [false, (msg.bytesize > INSTALL_LOG_TAIL_MAX ? msg.byteslice(-INSTALL_LOG_TAIL_MAX..) : msg).scrub]
      end

      private

      def monotonic_ms
        (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).round
      end

      # One durable outcome line per gem; a raising logger must never break
      # the never-raises contract (helper runs after every emit_step).
      def log_outcome(gem:, version:, outcome:, code: nil, duration_ms:, tail: nil)
        return unless @logger

        @logger.puts("update gem=#{gem} version=#{version || '-'} outcome=#{outcome} " \
                     "code=#{code || '-'} duration_ms=#{duration_ms} tail=#{tail || '-'}")
      rescue StandardError
        nil
      end

      # Step-callback dispatch for the daemon journal: nil callback is a
      # no-op; a raising callback must never break the never-raises contract.
      def emit_step(on_step, gem, step, detail)
        return unless on_step

        on_step.call(gem, step, detail)
      rescue StandardError
        nil
      end

      # Local installed state for the B8-S1 comparison. RubyGems writes no
      # checksums.yaml.gz on disk (verified on 3.5.22); the one local artifact
      # whose SHA-256 equals the RubyGems API `sha` is the cached `.gem`:
      # spec.cache_file -> <gemdir>/cache/<gem>-<version>.gem. Unknown -> nil
      # -> install. Never raises.
      def local_state(gem)
        specs = Gem::Specification.find_all_by_name(gem)
        spec = specs.max_by(&:version)
        return nil unless spec

        sha = nil
        if spec.cache_file.is_a?(String) && File.file?(spec.cache_file)
          sha = Digest::SHA256.file(spec.cache_file).hexdigest
        end
        { version: spec.version.to_s, sha: sha }
      rescue StandardError
        nil
      end

      # Injected local probe; a raising callable is treated as unknown (nil).
      def safe_local_state(gem)
        @local_state.call(gem)
      rescue StandardError
        nil
      end

      # Per-gem verdict + `verifying` detail (verdict-first, <= 64 chars):
      #   update  : no local spec, or local version differs from target
      #   same    : version equal AND local sha equals target sha (case-insensitive)
      #   diff    : version equal AND local sha differs
      #   unknown : version equal AND local sha unknown
      # Returns [verdict, detail]; detail = "verdict cur=… tgt=… sha=…" with a
      # 12-hex prefix of the local sha (or '-' when unknown).
      def compare_local(local, version, sha)
        local_version = local.is_a?(Hash) ? local[:version] : nil
        local_sha = local.is_a?(Hash) ? local[:sha] : nil
        if local_version.nil? || local_version != version
          ['update', "update cur=#{local_version || '-'} tgt=#{version} sha=#{sha[0, 12]}"]
        elsif local_sha.nil?
          ['unknown', "unknown cur=#{local_version} tgt=#{version} sha=#{sha[0, 12]}"]
        elsif local_sha.casecmp?(sha)
          ['same', "same cur=#{local_version} tgt=#{version} sha=#{sha[0, 12]}"]
        else
          ['diff', "diff cur=#{local_version} tgt=#{version} sha=#{sha[0, 12]}"]
        end
      end

      # Whitelist reason tokens only — never the exception message (no URL or
      # host leak into result/journal/reply). Tokens: http_<ddd>, too_large,
      # too_many_redirects, timeout, tls_error, network_error, invalid_json,
      # invalid_metadata, invalid_download, error.
      def error_reason(e)
        return 'invalid_download' if e.is_a?(InvalidDownloadError)
        return 'invalid_json' if e.is_a?(JSON::ParserError)
        return 'timeout' if e.is_a?(Net::OpenTimeout) || e.is_a?(Net::ReadTimeout) || e.is_a?(Timeout::Error)
        return 'tls_error' if e.is_a?(OpenSSL::SSL::SSLError)
        return 'network_error' if e.is_a?(SystemCallError) || e.is_a?(SocketError) ||
                                  e.is_a?(IOError) || e.is_a?(EOFError)
        return 'too_large' if e.is_a?(RuntimeError) && e.message == 'rubygems response too large'
        return 'too_many_redirects' if e.is_a?(RuntimeError) && e.message == 'too many rubygems redirects'

        msg = e.message.to_s
        if e.is_a?(RuntimeError) && (m = msg.match(/\Arubygems responded (\d+)\z/))
          return "http_#{m[1]}"
        end
        'error'
      rescue StandardError
        'error'
      end

      # `failed` step detail: "code (reason)" when a reason token exists, else
      # the bare code. Max = "download_failed (too_many_redirects)" = 36 chars.
      def failed_detail(code, reason)
        reason ? "#{code} (#{reason})" : code.to_s
      end

      # Internal marker: fetched bytes were not a String (contract violation,
      # never a real exception path — download_gem converts it to invalid_download).
      class InvalidDownloadError < StandardError; end

      # Fetch gem metadata. Returns [nil, version, sha, bytes, nil] on success
      # or ['metadata_failed', nil, nil, nil, reason]. Never raises.
      def fetch_metadata(gem)
        meta = begin
          JSON.parse(@http_get.call("https://rubygems.org/api/v1/gems/#{gem}.json"))
        rescue StandardError => e
          return ['metadata_failed', nil, nil, nil, error_reason(e)]
        end
        version = meta.is_a?(Hash) && meta['version'].is_a?(String) && meta['version'].match?(VERSION_RE) ? meta['version'] : nil
        sha = meta.is_a?(Hash) && meta['sha'].is_a?(String) && meta['sha'].match?(SHA_RE) ? meta['sha'] : nil
        return ['metadata_failed', nil, nil, nil, 'invalid_metadata'] unless version && sha

        [nil, version, sha, nil, nil]
      rescue StandardError => e
        ['metadata_failed', nil, nil, nil, error_reason(e)]
      end

      # Fetch gem bytes (capped). Returns [nil, bytes, nil] on success or
      # ['download_failed', nil, reason]. Never raises.
      def download_gem(gem, version)
        bytes = begin
          @http_get.call("https://rubygems.org/gems/#{gem}-#{version}.gem", max_bytes: MAX_GEM_BYTES)
        rescue StandardError => e
          return ['download_failed', nil, error_reason(e)]
        end
        return ['download_failed', nil, 'invalid_download'] unless bytes.is_a?(String)

        [nil, bytes, nil]
      rescue StandardError => e
        ['download_failed', nil, error_reason(e)]
      end

      def signal_group(pid, sig)
        return unless pid

        Process.kill(sig, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
