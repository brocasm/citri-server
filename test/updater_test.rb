# frozen_string_literal: true

require_relative 'test_helper'
require 'digest'
require 'json'
require 'openssl'
require 'citri/dashboard/updater'

# info-update-release Task C + Phase 17 (B8): the Updater contract. Fully
# injected (http_get, install, local_state): no network, no host config, no
# real gem install.
class UpdaterTest < Minitest::Test
  include Citri::Dashboard

  BYTES = 'gem-bytes-payload'
  SHA = Digest::SHA256.hexdigest(BYTES)

  # Deterministic local probe for injected runs: nothing installed, so every
  # gem is a fresh install regardless of the container's gem home.
  NO_LOCAL = ->(_gem) { nil }

  # Fake http_get answering metadata by gem name and .gem downloads by name.
  def fake_http(gems)
    calls = []
    http = lambda do |url, max_bytes: nil|
      calls << [url, max_bytes]
      return BYTES if url.end_with?('.gem')
      gem = url[%r{/api/v1/gems/([^.]+)\.json}, 1]
      meta = gems[gem]
      raise Errno::ECONNREFUSED, url if meta.nil? || meta == :raise
      return meta if meta.is_a?(String) # raw body passthrough (invalid JSON etc.)
      JSON.generate(meta)
    end
    [http, calls]
  end

  # Metadata + download stub for one gem at version 0.2.1.
  def ok_meta(version = '0.2.1', sha: SHA)
    { 'version' => version, 'sha' => sha }
  end

  def test_success_installs_verified_gem_and_removes_temp_dir
    gems = { 'citri-server' => ok_meta }
    http, calls = fake_http(gems)
    installed = []
    temp_dirs = []
    install = lambda do |path|
      installed << path
      temp_dirs << File.dirname(path)
      # The file exists, is owner-only, and holds the downloaded bytes.
      assert File.file?(path)
      assert_equal 0o600, File.stat(path).mode & 0o7777
      assert_equal BYTES, File.binread(path)
      [true, '']
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: http,
                         install: install).update

    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
    assert_equal 1, installed.size
    assert_equal ['https://rubygems.org/api/v1/gems/citri-server.json',
                  'https://rubygems.org/gems/citri-server-0.2.1.gem'], calls.map(&:first)
    refute Dir.exist?(temp_dirs.first), 'temp dir removed after update'
  end

  def test_metadata_failures_report_metadata_failed_without_installing
    bad_metas = {
      'g-404' => { 'message' => 'Not Found' },
      'g-raise' => :raise,
      'g-nonjson' => '<html>',
      'g-noversion' => { 'sha' => SHA },
      'g-nosha' => { 'version' => '0.2.1' },
      'g-shortsha' => { 'version' => '0.2.1', 'sha' => 'abc' },
      'g-badsha' => { 'version' => '0.2.1', 'sha' => 'z' * 64 },
      'g-badversion' => { 'version' => '../etc', 'sha' => SHA }
    }
    # Phase 17 D-B: every metadata failure carries a whitelisted reason token.
    expected_reasons = {
      'g-404' => 'invalid_metadata',
      'g-raise' => 'network_error',
      'g-nonjson' => 'invalid_json',
      'g-noversion' => 'invalid_metadata',
      'g-nosha' => 'invalid_metadata',
      'g-shortsha' => 'invalid_metadata',
      'g-badsha' => 'invalid_metadata',
      'g-badversion' => 'invalid_metadata'
    }
    bad_metas.each_key do |gem|
      http, _calls = fake_http(gem => bad_metas[gem])
      install_calls = 0
      result = Updater.new(gems: [gem], config_dir: false,
                           http_get: ->(url, max_bytes: nil) { http.call(url, max_bytes: max_bytes) },
                           install: ->(_path) { install_calls += 1; [true, ''] },
                           local_state: NO_LOCAL).update
      assert_equal false, result[:ok], gem
      assert_equal({ gem: gem, code: 'metadata_failed', reason: expected_reasons[gem] },
                   result[:failed], gem)
      assert_equal 0, install_calls, "#{gem}: install must not be called"
      assert_equal [], result[:installed]
    end
  end

  def test_download_failure_and_oversize_report_download_failed
    http, _ = fake_http('citri-server' => ok_meta)
    # A download raise maps to download_failed; the 20 MiB cap itself is
    # enforced and covered by test_rubygems_raises_on_max_bytes_exceeded
    # (real RubyGems.get client).
    over = lambda do |_url, max_bytes: nil|
      raise 'rubygems response too large'
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: ->(url, max_bytes: nil) { url.end_with?('.gem') ? over.call(url, max_bytes: max_bytes) : http.call(url, max_bytes: max_bytes) },
                         install: ->(_path) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'download_failed', reason: 'too_large' },
                 result[:failed])

    raisey = lambda do |url, max_bytes: nil|
      raise Errno::ECONNRESET, url if url.end_with?('.gem')
      JSON.generate(ok_meta)
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: raisey,
                         install: ->(_path) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'download_failed', reason: 'network_error' },
                 result[:failed])
  end

  def test_checksum_mismatch_reports_checksum_mismatch_without_installing
    http, _ = fake_http('citri-server' => ok_meta(sha: 'f' * 64))
    install_calls = 0
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: http,
                         install: ->(_path) { install_calls += 1; [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'checksum_mismatch' }, result[:failed])
    assert_equal 0, install_calls
  end

  def test_install_failure_stops_before_further_gems
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    installs = []
    result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                         http_get: ->(url, max_bytes: nil) { url.end_with?('.gem') ? BYTES : http.call(url, max_bytes: max_bytes) },
                         install: lambda do |path|
                           installs << path
                           [false, 'permission denied']
                         end,
                         local_state: NO_LOCAL).update
    assert_equal false, result[:ok]
    # Task 09-01: install-not-ok now carries the gem_install stderr tail.
    assert_equal({ gem: 'citri-server', code: 'install_failed', log: 'permission denied' },
                 result[:failed])
    assert_equal [], result[:installed]
    assert_equal 1, installs.size, 'no further gems attempted after the failure'
  end

  def test_gem_list_is_ordered_and_deduplicated
    order = []
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta,
                         'citri-qwen4-rx7900xtx' => ok_meta })
    Updater.new(gems: %w[citri-server citri citri-qwen4-rx7900xtx citri], config_dir: false,
                http_get: ->(url, max_bytes: nil) {
                  order << url[%r{/gems/([^.]+)\.}, 1] if url.end_with?('.json')
                  url.end_with?('.gem') ? BYTES : http.call(url, max_bytes: max_bytes)
                },
                install: ->(_path) { [true, ''] },
                local_state: NO_LOCAL).update
    assert_equal %w[citri-server citri citri-qwen4-rx7900xtx], order
  end

  def test_default_gems_without_config_dir_are_the_base_gems
    updater = Updater.new(config_dir: false)
    assert_equal %w[citri-server citri], updater.default_gems
  end

  # install raising (not returning [false, ...]) must be install_failed for
  # that gem, keep earlier installs, and not abort as metadata_failed.
  def test_install_raising_reports_install_failed_and_keeps_earlier_installs
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    calls = 0
    install = lambda do |_path|
      calls += 1
      raise RuntimeError, 'install exploded' if calls == 2
      [true, '']
    end
    result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                         http_get: http, install: install,
                         local_state: NO_LOCAL).update
    assert_equal false, result[:ok]
    assert_equal({ gem: 'citri', code: 'install_failed' }, result[:failed])
    assert_equal [{ gem: 'citri-server', version: '0.2.1' }], result[:installed]
    assert_equal 2, calls
  end

  # An exception escaping the per-gem inner rescue (here: Digest::SHA256
  # blowing up on the 2nd gem) must not discard earlier installs nor lose the
  # failing gem: the outer rescue returns the hoisted installed list and the
  # current gem, not gem: nil / installed: [] (review fix).
  def test_outer_rescue_keeps_partial_installs_and_failed_gem
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    install = ->(_path) { [true, ''] }
    original = Digest::SHA256.method(:hexdigest)
    calls = 0
    Digest::SHA256.define_singleton_method(:hexdigest) do |*args|
      calls += 1
      raise RuntimeError, 'checksum exploded' if calls == 2
      original.call(*args)
    end
    begin
      result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                          http_get: http, install: install,
                          local_state: NO_LOCAL).update
    ensure
      Digest::SHA256.define_singleton_method(:hexdigest, original)
    end
    assert_equal false, result[:ok]
    assert_equal [{ gem: 'citri-server', version: '0.2.1' }], result[:installed]
    # Phase 17 D-B: the outer rescue maps unknown exceptions to reason 'error'.
    assert_equal({ gem: 'citri', code: 'metadata_failed', reason: 'error' }, result[:failed])
  end

  # --- Task 09-01: on_step step callback + failed[:log] stderr capture ---

  # Run one update with a collecting on_step callback; returns [result, steps]
  # where each step is [gem, step, detail].
  def run_update_with_steps(gems:, http:, install:, local_state: nil, logger: nil)
    steps = []
    result = Updater.new(gems: gems, config_dir: false, http_get: http, install: install,
                         local_state: local_state || NO_LOCAL, logger: logger)
                   .update(on_step: ->(gem, step, detail) { steps << [gem, step, detail] })
    [result, steps]
  end

  def test_on_step_single_gem_success_order
    http, _ = fake_http('citri-server' => ok_meta)
    result, steps = run_update_with_steps(gems: %w[citri-server], http: http,
                                          install: ->(_path) { [true, ''] })
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
    assert_equal [['citri-server', 'fetching', nil],
                  ['citri-server', 'verifying', "update cur=- tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri-server', 'installing', '0.2.1'], ['citri-server', 'ready', '0.2.1']], steps
  end

  def test_on_step_two_gems_first_ok_second_install_fails
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    installs = 0
    install = lambda do |_path|
      installs += 1
      installs == 2 ? [false, 'boom'] : [true, '']
    end
    result, steps = run_update_with_steps(gems: %w[citri-server citri], http: http, install: install)
    assert_equal false, result[:ok]
    assert_equal [{ gem: 'citri-server', version: '0.2.1' }], result[:installed]
    assert_equal [['citri-server', 'fetching', nil],
                  ['citri-server', 'verifying', "update cur=- tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri-server', 'installing', '0.2.1'], ['citri-server', 'ready', '0.2.1'],
                  ['citri', 'fetching', nil],
                  ['citri', 'verifying', "update cur=- tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri', 'installing', '0.2.1'], ['citri', 'failed', 'install_failed']], steps
  end

  def test_failure_codes_emit_failed_with_code_and_no_ready
    # metadata_failed (no install call): invalid body -> invalid_metadata
    http, _ = fake_http('g' => { 'message' => 'Not Found' })
    result, steps = run_update_with_steps(gems: %w[g], http: http, install: ->(_p) { [true, ''] })
    assert_equal({ gem: 'g', code: 'metadata_failed', reason: 'invalid_metadata' }, result[:failed])
    assert_equal [['g', 'fetching', nil], ['g', 'failed', 'metadata_failed (invalid_metadata)']], steps

    # download_failed (network_error)
    raisey = lambda do |url, max_bytes: nil|
      raise Errno::ECONNRESET, url if url.end_with?('.gem')
      JSON.generate(ok_meta)
    end
    result, steps = run_update_with_steps(gems: %w[citri-server], http: raisey,
                                          install: ->(_p) { [true, ''] })
    assert_equal({ gem: 'citri-server', code: 'download_failed', reason: 'network_error' },
                 result[:failed])
    assert_equal [['citri-server', 'fetching', nil],
                  ['citri-server', 'verifying', "update cur=- tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri-server', 'failed', 'download_failed (network_error)']], steps

    # checksum_mismatch: no reason key (exact-equality stays)
    http, _ = fake_http('citri-server' => ok_meta(sha: 'f' * 64))
    result, steps = run_update_with_steps(gems: %w[citri-server], http: http,
                                          install: ->(_p) { [true, ''] })
    assert_equal({ gem: 'citri-server', code: 'checksum_mismatch' }, result[:failed])
    assert_equal [['citri-server', 'fetching', nil],
                  ['citri-server', 'verifying', "update cur=- tgt=0.2.1 sha=ffffffffffff"],
                  ['citri-server', 'failed', 'checksum_mismatch']], steps
  end

  def test_install_not_ok_failure_carries_stderr_in_log
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [false, 'gem install stderr'] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'install_failed', log: 'gem install stderr' },
                 result[:failed])
  end

  # The install-raises rescue path has no process output: exact hash equality
  # pins :log absent. metadata/checksum hashes are pinned above the same way.
  def test_install_raising_failure_has_no_log_key
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { raise 'boom' },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'install_failed' }, result[:failed])
  end

  def test_update_logs_outcome_per_gem
    logger = StringIO.new
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [true, ''] }, logger: logger,
                         local_state: NO_LOCAL).update
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
    assert_match(/update gem=citri-server version=0\.2\.1 outcome=installed code=- duration_ms=\d+ tail=-/,
                 logger.string)
  end

  def test_update_logs_failed_install_tail_bounded
    logger = StringIO.new
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [false, 'gem install stderr'] }, logger: logger,
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'install_failed', log: 'gem install stderr' },
                 result[:failed])
    assert_match(/update gem=citri-server version=0\.2\.1 outcome=failed code=install_failed duration_ms=\d+ tail=gem install stderr/,
                 logger.string)
  end

  def test_update_raising_logger_never_breaks_contract
    http, _ = fake_http('citri-server' => ok_meta)
    exploding = Object.new
    def exploding.puts(_msg)
      raise 'logger exploded'
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [true, ''] }, logger: exploding,
                         local_state: NO_LOCAL).update
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  def test_install_log_tail_bounded_to_max
    assert_equal 2048, Citri::Dashboard::Updater::INSTALL_LOG_TAIL_MAX
    # Not-ok installs surface the tail; gem_install applies the bound.
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [false, 'x' * 5000] },
                         local_state: NO_LOCAL).update
    assert_equal 5000, result[:failed][:log].bytesize
  end

  def test_on_step_raising_never_breaks_the_contract
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [true, ''] },
                         local_state: NO_LOCAL)
                   .update(on_step: ->(_gem, _step, _detail) { raise 'callback exploded' })
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  def test_omitted_on_step_keeps_result_and_signature
    http, _ = fake_http('citri-server' => ok_meta)
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  # --- Phase 17 (B8-S1): local version+SHA comparison, unchanged skip ---

  def test_local_same_version_and_sha_skips_download_and_install
    http, calls = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    local_state = ->(gem) { { version: '0.2.1', sha: SHA } }
    installs = 0
    logger = StringIO.new
    result, steps = run_update_with_steps(gems: %w[citri-server citri], http: http,
                                          install: ->(_path) { installs += 1; [true, ''] },
                                          local_state: local_state, logger: logger)
    assert_equal({ ok: true, installed: [],
                   unchanged: [{ gem: 'citri-server', version: '0.2.1' },
                               { gem: 'citri', version: '0.2.1' }] }, result)
    assert_equal 0, installs, 'no gem install for unchanged gems'
    assert_equal ['https://rubygems.org/api/v1/gems/citri-server.json',
                  'https://rubygems.org/api/v1/gems/citri.json'], calls.map(&:first),
                 'no .gem download for unchanged gems'
    assert_equal [['citri-server', 'fetching', nil],
                  ['citri-server', 'verifying', "same cur=0.2.1 tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri-server', 'unchanged', '0.2.1'],
                  ['citri', 'fetching', nil],
                  ['citri', 'verifying', "same cur=0.2.1 tgt=0.2.1 sha=#{SHA[0, 12]}"],
                  ['citri', 'unchanged', '0.2.1']], steps
    assert_match(/update gem=citri-server version=0\.2\.1 outcome=unchanged code=- duration_ms=/,
                 logger.string)
  end

  def test_local_same_version_different_sha_reinstalls
    http, _ = fake_http('citri-server' => ok_meta)
    local_state = ->(_gem) { { version: '0.2.1', sha: 'a' * 64 } }
    installs = 0
    result, steps = run_update_with_steps(gems: %w[citri-server], http: http,
                                          install: ->(_path) { installs += 1; [true, ''] },
                                          local_state: local_state)
    assert(steps.any? { |gem, step, detail| step == 'verifying' && detail.to_s.start_with?('diff cur=0.2.1 tgt=0.2.1 sha=') },
           "steps must include a diff verifying verdict: #{steps.inspect}")
    assert(steps.any? { |gem, step, _d| step == 'installing' }, 'installing step expected')
    assert(steps.any? { |gem, step, _d| step == 'ready' }, 'ready step expected')
    assert_equal 1, installs
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  def test_local_unknown_sha_reinstalls
    http, _ = fake_http('citri-server' => ok_meta)
    local_state = ->(_gem) { { version: '0.2.1', sha: nil } }
    installs = 0
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { installs += 1; [true, ''] },
                         local_state: local_state).update
    assert_equal 1, installs
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  def test_local_state_raising_is_treated_as_unknown
    http, _ = fake_http('citri-server' => ok_meta)
    installs = 0
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: http,
                         install: ->(_path) { installs += 1; [true, ''] },
                         local_state: ->(_gem) { raise 'probe exploded' }).update
    assert_equal 1, installs
    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
  end

  def test_mixed_unchanged_and_installed_gems
    http, _ = fake_http({ 'a' => ok_meta, 'b' => ok_meta })
    local_state = lambda do |gem|
      gem == 'a' ? { version: '0.2.1', sha: SHA } : nil
    end
    installs = 0
    result = Updater.new(gems: %w[a b], config_dir: false, http_get: http,
                         install: ->(_path) { installs += 1; [true, ''] },
                         local_state: local_state).update
    assert_equal 1, installs
    assert_equal({ ok: true, installed: [{ gem: 'b', version: '0.2.1' }],
                   unchanged: [{ gem: 'a', version: '0.2.1' }] }, result)
  end

  def test_failure_reason_tokens_cover_rubygems_cases_and_never_leak_urls
    # metadata raising the hardened-client 404 RuntimeError -> http_404
    meta404 = ->(_url, max_bytes: nil) { raise RuntimeError, 'rubygems responded 404' }
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: meta404,
                         install: ->(_p) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'metadata_failed', reason: 'http_404' },
                 result[:failed])

    # metadata raising Net::OpenTimeout with a URL in its message -> timeout,
    # and the URL must never leak into the result.
    meta_timeout = ->(_url, max_bytes: nil) { raise Net::OpenTimeout.new('https://rubygems.org/api/v1/gems/x.json') }
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: meta_timeout,
                         install: ->(_p) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'metadata_failed', reason: 'timeout' },
                 result[:failed])
    refute_includes JSON.generate(result), 'rubygems.org'
    refute_includes JSON.generate(result), 'http'

    # download raising the too-many-redirects RuntimeError -> too_many_redirects
    redir_http, _ = fake_http('citri-server' => ok_meta)
    dl = lambda do |url, max_bytes: nil|
      if url.end_with?('.gem')
        raise RuntimeError, 'too many rubygems redirects'
      else
        redir_http.call(url, max_bytes: max_bytes)
      end
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: dl,
                         install: ->(_p) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'download_failed', reason: 'too_many_redirects' },
                 result[:failed])

    # download raising OpenSSL::SSL::SSLError -> tls_error
    tls_http, _ = fake_http('citri-server' => ok_meta)
    tls = lambda do |url, max_bytes: nil|
      if url.end_with?('.gem')
        raise OpenSSL::SSL::SSLError, 'x'
      else
        tls_http.call(url, max_bytes: max_bytes)
      end
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false, http_get: tls,
                         install: ->(_p) { [true, ''] },
                         local_state: NO_LOCAL).update
    assert_equal({ gem: 'citri-server', code: 'download_failed', reason: 'tls_error' },
                 result[:failed])

    # result[:failed] never includes the exception message: each token result
    # must not carry the class name or message text of the exception raised.
    refute_includes result[:failed][:reason].to_s, 'SSLError'
  end

  def test_default_local_state_reads_installed_spec_and_cache_sha
    updater = Updater.new(config_dir: false)
    specs = Gem::Specification.find_all_by_name('minitest')
    spec = specs.max_by(&:version)
    refute_nil spec, 'minitest is installed by the container command'
    local = updater.send(:local_state, 'minitest')
    assert_equal spec.version.to_s, local[:version]
    if spec.cache_file.is_a?(String) && File.file?(spec.cache_file)
      assert_equal Digest::SHA256.file(spec.cache_file).hexdigest, local[:sha]
    else
      assert_nil local[:sha]
    end
    assert_nil updater.send(:local_state, 'no-such-gem-xyz')
  end

  # gem_install must not TERM a still-running process before the deadline:
  # a real `gem install` of a valid .gem (which takes >0.1 s) must succeed.
  def test_gem_install_completes_a_real_install_without_premature_term
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'citri-updater-test.gemspec'), <<~GEMSPEC)
        Gem::Specification.new do |s|
          s.name = 'citri-updater-test'
          s.version = '0.0.1'
          s.summary = 'updater test gem'
          s.authors = ['test']
          s.files = []
        end
      GEMSPEC
      Dir.chdir(dir) do
        system(RbConfig.ruby, '-S', 'gem', 'build', 'citri-updater-test.gemspec',
               out: File::NULL, err: File::NULL)
      end
      gem_file = File.join(dir, 'citri-updater-test-0.0.1.gem')
      assert File.file?(gem_file), 'test gem build failed'
      ok, err = Updater.new(config_dir: false).gem_install(gem_file)
      assert_equal true, ok, "gem_install failed: #{err}"
      assert_equal '', err
    end
  end

  def test_install_timeout_budget_covers_a_full_engine_build
    assert_operator Updater::INSTALL_TIMEOUT_S, :>=, 900,
                    'engine gems compile llama.cpp from source; 180 s killed them mid-build'
    assert_operator Citri::Dashboard::Server::UPDATE_TIMEOUT, :>=,
                    Updater::INSTALL_TIMEOUT_S * 4 + 60,
                    'UPDATE_TIMEOUT must outlive every gem install + fetch slack'
  end

  def test_default_gems_include_catalog_engine_gems
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_qwen4.ru'),
                 "MODELS = ['q1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
      File.write(File.join(root, 'config_noengine.ru'), "MODELS = ['n1']\n")
      conf = File.join(root, 'server.conf')
      File.write(conf, <<~CONF)
        CITRI_USER='u'
        CITRI_DIR='#{root}'
        CITRI_ALLOWED_HOST='127.0.0.1'
        CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
        CITRI_SERVER_SOCKET='#{root}/control.sock'
        CITRI_SERVER_TOKEN_FILE='#{root}/token'
        CITRI_SERVER_AUDIT_LOG='#{root}/audit.jsonl'
        CITRI_CONFIG_DIR='#{root}'
      CONF
      updater = Updater.new(config_dir: conf)
      assert_equal %w[citri-server citri citri-qwen4-rx7900xtx], updater.default_gems
    end
  end

  # --- RubyGems client allowlist (delegated from Recorder in Task C) ---

  def test_rubygems_accepts_api_and_gem_paths
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/citri-server.json')
    RubyGems.validate_uri('https://rubygems.org/gems/citri-server-0.2.1.gem')
    # RubyGems permits uppercase gem names (review fix).
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/ZenTest.json')
    RubyGems.validate_uri('https://rubygems.org/gems/ZenTest-1.1.1.gem')
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/Citri-Server.json')
    RubyGems.validate_uri('https://rubygems.org/gems/Citri-Server-0.2.1.gem')
  end

  def test_rubygems_rejects_non_allowlisted_urls
    [
      'http://rubygems.org/api/v1/gems/citri.json',
      'https://evil.example.com/api/v1/gems/citri.json',
      'https://rubygems.org.evil.com/api/v1/gems/citri.json',
      'https://rubygems.org/api/v1/versions/citri.json',
      'https://rubygems.org/api/v1/gems/citri.json?x=1',
      'https://rubygems.org/api/v1/gems/citri',
      'https://rubygems.org/gems/citri-server.gem',          # no version
      'https://rubygems.org/gems/../etc.gem',                # traversal
    ].each do |url|
      assert_raises(ArgumentError, url) { RubyGems.validate_uri(url) }
    end
  end

  # --- RubyGems redirects / max_bytes (Net::HTTP.start stub, restored in ensure) ---

  def redirect_response(location)
    resp = Net::HTTPMovedPermanently.allocate
    resp.define_singleton_method(:[]) { |_key| location }
    resp
  end

  def ok_response(body)
    resp = Net::HTTPSuccess.allocate
    resp.define_singleton_method(:body) { body }
    resp
  end

  def test_rubygems_follows_up_to_three_same_host_redirects
    final = 'https://rubygems.org/api/v1/gems/citri.json'
    queue = [redirect_response(final), ok_response(JSON.generate('version' => '0.2.0'))].dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_equal JSON.generate('version' => '0.2.0'),
                   RubyGems.get('https://rubygems.org/api/v1/gems/citri.json')
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_rejects_cross_host_redirect
    queue = [redirect_response('https://evil.example.com/api/v1/gems/citri.json')].dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(ArgumentError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json') }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_refuses_more_than_three_redirects
    queue = Array.new(5) { redirect_response('https://rubygems.org/api/v1/gems/citri.json') }.dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json') }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_raises_on_max_bytes_exceeded
    body = 'x' * 100
    http_double = Object.new
    resp = Net::HTTPSuccess.allocate
    resp.define_singleton_method(:body) { body }
    http_double.define_singleton_method(:request) { |_req| resp }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json', max_bytes: 10) }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end
end
