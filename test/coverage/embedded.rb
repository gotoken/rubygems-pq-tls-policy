# frozen_string_literal: true

# Scenarios where an application, not the `bundle` command line, makes the
# connections, plus the credential and unrelated-traffic controls.

module CoverageScenarios
  FETCH = <<~RUBY
    require "rubygems/remote_fetcher"
    paths.each { |path| Gem::RemoteFetcher.fetcher.fetch_path("https://gems.test/" + path) }
    puts "fetched"
  RUBY

  define("inline", via: :ruby) do |c|
    c.ruby_script(<<~RUBY)
      require "bundler/inline"
      gemfile(true) do
        source "#{SOURCE}"
        gem "pqfix_app"
      end
      require "pqfix_app"
      puts "loaded"
    RUBY
  end

  setup_script = "require \"bundler/setup\"\nrequire \"pqfix_app\"\nputs \"loaded\"\n"

  define("setup-auto-install", via: :ruby) do |c|
    c.env["BUNDLE_AUTO_INSTALL"] = "true"
    c.gemfile('"pqfix_app"')
    c.ruby_script(setup_script)
  end

  # Without auto-install nothing may be fetched.
  define("setup-without-auto-install", variants: %w[compliant], offline: true, via: :ruby,
    succeeded: ->(statuses, _) { statuses != [0] }) do |c|
    c.gemfile('"pqfix_app"')
    c.ruby_script(setup_script)
  end

  define("exec-auto-install") do |c|
    c.env["BUNDLE_AUTO_INSTALL"] = "true"
    c.gemfile('"pqfix_app"')
    c.bundle("exec", "ruby", "-e", "require 'pqfix_app'")
  end

  define("remote-fetcher", via: :ruby) do |c|
    c.ruby_script("paths = %w[versions]\n" + FETCH)
  end

  define("connection-reuse", reuse: true, via: :ruby) do |c|
    c.ruby_script("paths = %w[versions names info/pqfix_app info/pqfix_base specs.4.8.gz]\n" + FETCH)
  end

  # other.test and downloads.test stand for the application's own servers. They
  # are classic in both variants and must be neither reported nor blocked.
  define("unrelated-traffic", unrelated: ["other.test", "downloads.test"], via: :ruby) do |c|
    c.ruby_script(<<~RUBY)
      require "rubygems/remote_fetcher"
      require "net/http"
      require "openssl"
      require "socket"

      def application_traffic
        response = ::Net::HTTP.get_response(URI("https://other.test/versions"))
        abort "::Net::HTTP got \#{response.code}" unless response.code == "200"
        ssl = OpenSSL::SSL::SSLSocket.new(TCPSocket.new("downloads.test", 443), OpenSSL::SSL::SSLContext.new)
        ssl.sync_close = true
        ssl.hostname = "downloads.test"
        ssl.connect
        ssl.write("GET /names HTTP/1.1\\r\\nHost: downloads.test\\r\\nConnection: close\\r\\n\\r\\n")
        abort "raw OpenSSL failed" unless ssl.read.start_with?("HTTP/1.1 200")
        ssl.close
        puts "application traffic ok"
      end

      application_traffic
      begin
        Gem::RemoteFetcher.fetcher.fetch_path("https://gems.test/versions")
      ensure
        application_traffic
      end
    RUBY
  end

  SECRET = "fixture-secret-pw"
  AUTH_SOURCE = "https://fixture-user:#{SECRET}@gems.test"

  define("auth-source-credentials", secret: SECRET,
    listeners: { "gems.test" => { "require_auth" => "fixture-user:#{SECRET}" } }) do |c|
    c.gemfile('"pqfix_app"', source: AUTH_SOURCE)
    c.bundle("install")
  end

  define("auth-401", variants: %w[compliant], secret: SECRET, succeeded: ->(statuses, output) { statuses != [0] && output.match?(/401|authenticat|bad username or password/i) },
    listeners: { "gems.test" => { "require_auth" => "fixture-user:another-password" } }) do |c|
    c.gemfile('"pqfix_app"', source: AUTH_SOURCE)
    c.bundle("install")
  end
end
