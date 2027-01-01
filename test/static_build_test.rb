# frozen_string_literal: true

require_relative 'test_helper'

class StaticBuildTest < Minitest::Test
  # Harness includes the module under test and records containment checks so
  # the ArgumentError rescue ordering is directly observable.
  class Harness
    include Citri::Dashboard::RackSupport::StaticBuild

    attr_reader :containment_calls

    def initialize(root)
      @containment_calls = 0
      init_static_build(root)
    end

    def contained_in_build_root?(decoded_path)
      @containment_calls += 1
      super
    end
  end

  def setup
    @build_root = Dir.mktmpdir('citri-static-build')
    FileUtils.mkdir_p(File.join(@build_root, '_app', 'immutable'))
    File.write(File.join(@build_root, 'index.html'), '<!doctype html><title>Citri</title>')
    File.write(File.join(@build_root, '_app', 'immutable', 'app.abc123.js'), 'console.log("citri");')
    File.write(File.join(@build_root, 'settings.html'), '<!doctype html><title>Settings</title>')
    File.write(File.join(@build_root, 'plain'), 'plain-file')
    FileUtils.mkdir_p(File.join(@build_root, 'sub'))
    File.write(File.join(@build_root, 'sub', 'page.html'), '<!doctype html><title>Page</title>')
    @static = Harness.new(@build_root)
    @outside = Dir.mktmpdir('citri-static-outside')
    File.write(File.join(@outside, 'secret.html'), '<!doctype html><title>Secret</title>')
    File.write(File.join(@outside, 'secret.txt'), 'TOP-SECRET-OUTSIDE-ROOT')
    File.symlink(@outside, File.join(@build_root, 'escape'))
    File.symlink(File.join(@outside, 'secret.txt'), File.join(@build_root, 'outside.html'))
  end

  def teardown
    FileUtils.remove_entry(@build_root) if @build_root && File.directory?(@build_root)
    FileUtils.remove_entry(@outside) if @outside && File.directory?(@outside)
  end

  def env_for(path)
    {
      'REQUEST_METHOD' => 'GET',
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'rack.input' => StringIO.new('')
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    body.close if body.respond_to?(:close)
    out
  end

  # Genuine RED: pre-change, decoded.split('/') at rack_support.rb:92 raises
  # ArgumentError: invalid byte sequence in UTF-8, so these paths error.
  def test_invalid_utf8_percent_encoded_paths_return_404_not_raise
    ['/monitor/%FF', '/monitor/%C3', '/monitor/sub%FF', '/monitor/foo%FF.html'].each do |path|
      status, headers, body = @static.monitor(env_for(path), path)
      assert_equal 404, status, "path #{path} did not return 404"
      assert_equal 'text/plain', headers['content-type']
      assert_equal "File not found\n", read_body(body)
    end
  end

  # Genuine RED via /monitor/%FF: pre-change it raises before assertions
  # complete. /monitor/%00 passes pre-change (404, no containment call).
  def test_null_byte_and_invalid_utf8_rejected_before_containment_check
    ['/monitor/%00', '/monitor/sub%00.txt', '/monitor/x%00y', '/monitor/%FF'].each do |path|
      status, _headers, _body = @static.monitor(env_for(path), path)
      assert_equal 404, status, "path #{path} did not return 404"
    end
    assert_equal 0, @static.containment_calls
  end

  # Characterization lock (passes pre-change; reported honestly, not a RED
  # signal): extensionless resolution, explicit .html, missing path, and a
  # directory-like path already behave correctly at HEAD (7d664de).
  def test_extensionless_path_resolves_to_html_when_present
    status, headers, body = @static.monitor(env_for('/monitor/settings'), '/monitor/settings')
    assert_equal 200, status
    assert_equal 'text/html; charset=utf-8', headers['content-type']
    assert_includes read_body(body), '<title>Settings</title>'
    assert_equal 'no-cache', headers['cache-control']
    assert_equal 'nosniff', headers['x-content-type-options']

    status, _headers, body = @static.monitor(env_for('/monitor/sub/page'), '/monitor/sub/page')
    assert_equal 200, status
    assert_includes read_body(body), '<title>Page</title>'

    assert_equal 200, @static.monitor(env_for('/monitor/settings.html'), '/monitor/settings.html')[0]

    status, _headers, body = @static.monitor(env_for('/monitor/plain'), '/monitor/plain')
    assert_equal 200, status
    assert_equal 'plain-file', read_body(body)

    status, _headers, body = @static.monitor(env_for('/monitor/missing'), '/monitor/missing')
    assert_equal 404, status
    assert_equal "File not found\n", read_body(body)

    # Directory-like path is not resolved to "settings/.html": no traversal/alias.
    assert_equal 404, @static.monitor(env_for('/monitor/settings/'), '/monitor/settings/')[0]
  end

  # Characterization lock (passes pre-change): traversal, dot-segment, dotfile
  # and symlink escape (including .html symlinks) stay 404 with no leak.
  def test_traversal_and_symlink_containment_preserved
    [
      '/monitor/../secret.html',
      '/monitor/%2e%2e/secret.html',
      '/monitor/.hidden',
      '/monitor/sub/../../secret.html',
      '/monitor/escape/secret.html',
      '/monitor/escape/secret',
      '/monitor/outside.html',
      '/monitor/outside'
    ].each do |path|
      status, _headers, body = @static.monitor(env_for(path), path)
      assert_equal 404, status, "path #{path} did not return 404"
      refute_includes read_body(body), 'TOP-SECRET-OUTSIDE-ROOT'
    end

    # Normal serving inside the build root still works after the guards.
    assert_equal 200, @static.monitor(env_for('/monitor/settings'), '/monitor/settings')[0]
  end
end