# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

# Real connections to local servers that record what reaches them, through
# the plugin's hook and through the launcher's guards.
class EnforcementTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  # Servers "a" and "b" have certificates of one CA signed with SHA-256 and
  # SHA-384. The policy allows only the first, so "a" is compliant and "b" is
  # not, on every runtime. "selfsigned" is not trusted by the client.
  PRELUDE = <<~'RUBY'
    require "openssl"
    require "socket"
    require "tempfile"
    require "rubygems/remote_fetcher"

    # RubyGems older than 3.5 has no copy of net-http and uses ::Net::HTTP.
    VENDORED = defined?(Gem::Net::HTTP) && !(defined?(::Net::HTTP) && Gem::Net::HTTP.equal?(::Net::HTTP))
    HTTP = VENDORED ? Gem::Net::HTTP : (require "net/http"; ::Net::HTTP)

    def certificate(name, digest, issuer = nil, issuer_key = nil)
      key = OpenSSL::PKey::RSA.new(2048)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = rand(1 << 30)
      cert.subject = OpenSSL::X509::Name.parse("/CN=#{name}")
      cert.issuer = issuer ? issuer.subject : cert.subject
      cert.public_key = key.public_key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      factory = OpenSSL::X509::ExtensionFactory.new(issuer || cert, cert)
      cert.add_extension(factory.create_extension("basicConstraints", issuer ? "CA:FALSE" : "CA:TRUE", true))
      cert.add_extension(factory.create_extension("subjectAltName", "DNS:localhost,IP:127.0.0.1")) if issuer || name == "selfsigned"
      cert.sign(issuer_key || key, digest)
      [cert, key]
    end

    CA, CA_KEY = certificate("test ca", "SHA256")
    EVENTS = Queue.new

    # Keeps connections open and answers every request; with a block, the
    # block gives the response head for a path.
    def serve(name, cert_and_key = nil, &respond)
      tcp = TCPServer.new("127.0.0.1", 0)
      server = tcp
      if cert_and_key
        context = OpenSSL::SSL::SSLContext.new
        context.cert, context.key = cert_and_key
        server = OpenSSL::SSL::SSLServer.new(tcp, context)
        server.start_immediately = false
      end
      Thread.new do
        loop do
          client = server.accept
          # One log per connection: threads of two connections have no order.
          EVENTS << (log = ["#{name}:accept"])
          Thread.new(client, log) do |io, log|
            begin
              if cert_and_key
                io.accept
                log << "#{name}:handshake"
              end
              while (line = io.gets)
                path = line.split[1]
                nil until ["\r\n", nil].include?(io.gets)
                log << "#{name}:request #{path}"
                head = respond ? respond.call(path) : nil
                io.write(head || "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
              end
            rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
              # The client closes when the policy rejects the connection.
            ensure
              io.close rescue nil
            end
          end
        end
      end
      tcp.addr[1]
    end

    # Connection by connection, in the order they were accepted.
    def events
      sleep 0.3
      list = []
      list << EVENTS.pop until EVENTS.empty?
      list.flatten
    end

    # A connection made without RubyGems. Only the copy of net-http is hooked.
    def client(port, tls: true)
      abort "SKIP: ::Net::HTTP is never patched" unless VENDORED
      http = HTTP.new("localhost", port, nil)
      if tls
        http.use_ssl = true
        http.cert_store = OpenSSL::X509::Store.new
        http.cert_store.add_cert(CA)
      end
      http
    end

    def attempt
      result = yield
      puts "result=#{result.respond_to?(:body) ? result.body : result}"
    rescue StandardError => e
      puts "error=#{e.class}: #{e.message}"
    end

    # For Gem::RemoteFetcher, which reads the CA from the RubyGems configuration.
    CA_FILE = Tempfile.new(["ca", ".pem"]).tap { |f| f.write(CA.to_pem); f.close }
    Gem.configuration.ssl_ca_cert = CA_FILE.path
    def fetch(url)
      attempt { Gem::RemoteFetcher.new.fetch_path(url) }
    end

    A = certificate("a", "SHA256", CA, CA_KEY)
    B = certificate("b", "SHA384", CA, CA_KEY)
    ENV["RUBYGEMS_GEM_SERVER_TLS_ALLOWED_CERT_SIGNATURE_ALGORITHMS"] = A[0].signature_algorithm
    require "rubygems_pq_tls_policy"
  RUBY

  REQUIRED = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required" }.freeze
  OBSERVE = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_observe" }.freeze
  PLUGIN = "Gem::PqTlsPolicy.install_if_enabled or abort 'not installed'\n"
  # As the launcher does for `bundle exec`, where OpenSSL is not loaded at launch.
  LAUNCHER = <<~RUBY
    require "rubygems_pq_tls_policy/launcher"
    Gem::PqTlsPolicy::Launcher.send(:prepare, ["exec"], ">= 0.a")
  RUBY
  # RubyGems older than 3.5, where the pools of Gem::Request are wrapped.
  OLD_RUBYGEMS = <<~RUBY
    def (Gem::PqTlsPolicy).vendored_net_http; nil; end
    #{PLUGIN}
    abort "class was patched" if HTTP.ancestors.include?(Gem::PqTlsPolicy::PerConnectionCheck)
  RUBY

  def run_ruby(env, setup, body)
    clean = ENV.keys.grep(/\A(RUBYGEMS_GEM_SERVER_TLS_|BUNDLE|RUBY(OPT|LIB)\z)/).to_h { |key| [key, nil] }
    out, err, status = Open3.capture3(clean.merge(env), RbConfig.ruby, "-I", LIB, "-e", PRELUDE + setup + body)
    skip err.lines.first.chomp if err.start_with?("SKIP")
    skip "the launcher needs Gem::Net::HTTP" if setup == LAUNCHER && err.include?(NO_VENDORED_NET_HTTP)
    [out, err, status]
  end

  # Yields what each way of installing the check printed. The launcher is
  # left out where it refuses to run.
  def each_hook(env, body)
    HOOKS.each do |hook, setup|
      next if setup == LAUNCHER && !launcher_available?

      yield hook, *run_ruby(env, setup, body)
    end
  end

  def launcher_available?
    require "rubygems/request"
    !Gem::PqTlsPolicy.send(:vendored_net_http).nil?
  end

  NO_VENDORED_NET_HTTP = "this RubyGems has no Gem::Net::HTTP"
  # The launcher refuses a required policy where RubyGems has no copy of net-http.
  HOOKS = { "plugin" => PLUGIN, "old RubyGems" => OLD_RUBYGEMS, "launcher" => LAUNCHER }.freeze

  # --- plain HTTP

  def test_plain_http_source_is_refused_before_the_tcp_connection
    each_hook(REQUIRED, <<~'RUBY') do |hook, out, err, _status|
        port = serve("plain")
        fetch("http://localhost:#{port}/specs.4.8.gz")
        puts "events=#{events.inspect}"
      RUBY

      assert_includes out, 'error=Gem::PqTlsPolicy::Violation: RubyGems gem-server TLS policy violation: host="localhost" would be contacted without TLS', hook
      assert_includes out, "events=[]", hook
    end
  end

  def test_redirect_to_plain_http_is_refused_before_the_tcp_connection
    each_hook(REQUIRED, <<~'RUBY') do |hook, out, err, _status|
        plain = serve("plain")
        tls = serve("a", A) { |_path| "HTTP/1.1 302 Found\r\nLocation: http://localhost:#{plain}/moved\r\nContent-Length: 0\r\n\r\n" }
        fetch("https://localhost:#{tls}/gems/x.gem")
        puts "events=#{events.inspect}"
      RUBY

      # Current RubyGems refuses such a redirect itself; the policy does otherwise.
      assert_match(/would be contacted without TLS|redirecting to non-https resource/, out, hook)
      assert_includes out, 'events=["a:accept", "a:handshake", "a:request /gems/x.gem"]', hook
    end
  end

  def test_plain_http_is_reported_once_per_host_and_allowed_when_observing
    each_hook(OBSERVE, <<~'RUBY') do |hook, out, err, _status|
        port = serve("plain")
        2.times { fetch("http://localhost:#{port}/x") }
      RUBY

      assert_equal 2, out.scan("result=ok").size, hook + err
      assert_equal 1, err.scan("the connection to host=localhost is not TLS").size, hook
    end
  end

  # The proxy is spoken to in plain HTTP; the gem server behind it over TLS.
  def test_https_through_an_http_connect_proxy_is_allowed
    out, err, = run_ruby(REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE" => "1"), PLUGIN, <<~'RUBY')
      origin = serve("a", A)
      proxy = TCPServer.new("127.0.0.1", 0)
      Thread.new do
        loop do
          downstream = proxy.accept
          target = downstream.gets.split[1]
          nil until downstream.gets == "\r\n"
          EVENTS << "proxy:connect #{target.sub(/\d+\z/, 'PORT')}"
          upstream = TCPSocket.new("127.0.0.1", target.split(":").last.to_i)
          downstream.write("HTTP/1.1 200 Connection established\r\n\r\n")
          [[downstream, upstream], [upstream, downstream]].each do |from, to|
            Thread.new do
              loop { to.write(from.readpartial(16_384)) }
            rescue IOError, SystemCallError
              to.close rescue nil
            end
          end
        end
      end
      abort "SKIP: ::Net::HTTP is never patched" unless VENDORED
      http = HTTP.new("localhost", origin, "127.0.0.1", proxy.addr[1])
      http.use_ssl = true
      http.cert_store = OpenSSL::X509::Store.new.add_cert(CA)
      attempt { http.start { http.get("/x") } }
      puts "events=#{events.inspect}"
    RUBY

    assert_includes out, "result=ok", err
    assert_includes out, 'events=["proxy:connect localhost:PORT", "a:accept", "a:handshake", "a:request /x"]'
    assert_includes err, "cert_pq=true"
    assert_includes err, "authenticated=true"
  end

  def test_file_sources_are_unaffected
    out, err, = run_ruby(REQUIRED, PLUGIN, <<~'RUBY')
      file = Tempfile.new("local")
      file.write("local file")
      file.close
      fetch("file://#{file.path}")
    RUBY

    assert_includes out, "result=local file"
    assert_empty err
  end

  # --- one check per connection, also on older RubyGems

  def test_each_tls_connection_is_checked_once
    each_hook(REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE" => "1"), <<~'RUBY') do |hook, out, err, _status|
        port = serve("a", A)
        fetcher = Gem::RemoteFetcher.new
        2.times { attempt { fetcher.fetch_path("https://localhost:#{port}/x") } }
        puts "handshakes=#{events.count("a:handshake")}"
      RUBY

      assert_equal 2, out.scan("result=ok").size, hook + err
      handshakes = out[/handshakes=(\d+)/, 1].to_i
      assert_operator handshakes, :>=, 1
      assert_equal handshakes, err.scan("cert_pq=true cert_signature_source=peer_cert authenticated=true").size, hook
    end
  end

  # --- authentication

  def test_gemrc_ssl_verify_mode_none_is_rejected_before_any_request
    each_hook(REQUIRED, <<~'RUBY') do |hook, out, err, _status|
        Gem.configuration.instance_variable_set(:@ssl_verify_mode, 0) # as :ssl_verify_mode: 0 in gemrc
        port = serve("a", A)
        fetch("https://localhost:#{port}/x")
        puts "events=#{events.inspect}"
      RUBY

      assert_includes out, "TLS authentication policy violation", hook
      assert_includes out, "authenticated=false: certificate verification is switched off", hook
      assert_includes out, 'events=["a:accept", "a:handshake"]', hook
    end
  end

  def test_unverified_connection_is_observed_without_claiming_authentication
    out, err, = run_ruby(OBSERVE, PLUGIN, <<~'RUBY')
      Gem.configuration.instance_variable_set(:@ssl_verify_mode, 0) # as :ssl_verify_mode: 0 in gemrc
      port = serve("selfsigned", certificate("selfsigned", "SHA256"))
      fetch("https://localhost:#{port}/x")
    RUBY

    assert_includes out, "result=ok", err
    assert_includes err, "authenticated=false"
    refute_includes err, "authenticated=true"
  end

  def test_hostname_verification_switched_off_is_rejected
    out, = run_ruby(REQUIRED, PLUGIN, <<~'RUBY')
      port = serve("a", A)
      http = client(port)
      abort "SKIP" unless http.respond_to?(:verify_hostname=)
      http.verify_hostname = false
      attempt { http.start { http.get("/x") } }
      puts "events=#{events.inspect}"
    RUBY

    assert_includes out, "authenticated=false: hostname verification is switched off"
    assert_includes out, 'events=["a:accept", "a:handshake"]'
  end

  def test_ip_address_is_authenticated_against_the_certificate
    out, err, = run_ruby(REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE" => "1"), PLUGIN, <<~'RUBY')
      fetch("https://127.0.0.1:#{serve("a", A)}/x")
      other = certificate("other", "SHA256", CA, CA_KEY)
      other[0].extensions = other[0].extensions.reject { |e| e.oid == "subjectAltName" }
      other[0].sign(CA_KEY, "SHA256")
      fetch("https://127.0.0.1:#{serve("other", other)}/x")
      puts "requests=#{events.grep(/request/).inspect}"
    RUBY

    assert_includes out, "result=ok", err
    assert_equal 1, err.scan("authenticated=true").size
    # The certificate without the address is refused by RubyGems itself.
    assert_match(/error=.*(certificate|hostname)/i, out)
    assert_includes out, 'requests=["a:request /x"]'
  end

  def test_verify_callback_that_accepts_everything_is_rejected_as_unknown
    out, = run_ruby(REQUIRED, PLUGIN, <<~'RUBY')
      port = serve("selfsigned", certificate("selfsigned", "SHA256"))
      http = client(port)
      http.verify_callback = proc { true }
      attempt { http.start { http.get("/x") } }
      puts "events=#{events.inspect}"
    RUBY

    assert_includes out, "authenticated=unknown: a verify_callback that is not RubyGems' own"
    assert_includes out, 'events=["selfsigned:accept", "selfsigned:handshake"]'
  end

  # A session accepted without verification and resumed with verification on:
  # OpenSSL completes the handshake, and only verify_result tells.
  def test_resumed_unverified_session_is_never_reported_as_authenticated
    _out, err, = run_ruby({ "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1" }, PLUGIN, <<~'RUBY')
      port = serve("selfsigned", certificate("selfsigned", "SHA256"))
      http = client(port)
      http.verify_mode = OpenSSL::SSL::VERIFY_NONE
      attempt { http.start { http.get("/x") } }
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      attempt { http.start { http.get("/x") } }
    RUBY

    assert_includes err, "authenticated=false"
    refute_includes err, "authenticated=true"
  end

  # --- caught violations

  CAUGHT = <<~'RUBY'
    a = serve("a", A)
    b = serve("b", B)
    open_connection = client(a)
    open_connection.start
    attempt { open_connection.get("/first") }
    2.times { fetch("https://localhost:#{b}/violating") }
    attempt { open_connection.get("/on-open-connection") }
    attempt { client(a).start { |http| http.get("/new-connection") } }
    puts "events=#{events.inspect}"
  RUBY

  # The plugin keeps no state: every connection is judged by itself.
  def test_plugin_rechecks_each_connection_after_a_caught_violation
    out, err, status = run_ruby(REQUIRED, PLUGIN, CAUGHT)

    assert_equal 2, out.scan("error=Gem::PqTlsPolicy::Violation: RubyGems gem-server TLS certificate signature policy violation").size, out + err
    assert_equal ["ok"] * 3, out.scan(/^result=(.*)$/).flatten
    assert_includes out, 'events=["a:accept", "a:handshake", "a:request /first", ' \
      '"a:request /on-open-connection", "b:accept", "b:handshake", "b:accept", "b:handshake", ' \
      '"a:accept", "a:handshake", "a:request /new-connection"]'
    assert status.success?, "a rescued violation leaves the exit status to the caller"
  end

  # The launcher remembers the failure: nothing more is sent, and the exit
  # status is nonzero although every error was rescued.
  def test_launcher_refuses_everything_after_a_caught_violation
    out, err, status = run_ruby(REQUIRED, LAUNCHER, CAUGHT)

    assert_equal ["ok"], out.scan(/^result=(.*)$/).flatten, out + err
    assert_includes out, "error=Gem::PqTlsPolicy::Violation: RubyGems gem-server TLS certificate signature policy violation"
    assert_includes out, "error=Gem::PqTlsPolicy::Violation: connection refused because the TLS policy already failed"
    assert_includes out, "error=Gem::PqTlsPolicy::Violation: request refused because the TLS policy already failed"
    assert_includes out, 'events=["a:accept", "a:handshake", "a:request /first", "b:accept", "b:handshake"]'
    assert_equal 1, status.exitstatus
    assert_includes err, "TLS policy failure"
    assert_includes err, "2 later connection attempt(s) were refused"
    assert_includes err, "1 later request attempt(s) were refused"
  end

  def test_combined_policies_report_both_checks_on_a_rejected_connection
    env = REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "no-such-group",
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1", "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE" => "1")
    out, err, = run_ruby(env, <<~'RUBY', <<~'BODY')
      abort "SKIP" unless OpenSSL::SSL::SSLSocket.method_defined?(:group)
      Gem::PqTlsPolicy.install_hook!
    RUBY
      port = serve("b", B)
      fetch("https://localhost:#{port}/x")
      puts "events=#{events.inspect}"
    BODY
    skip "no SSLSocket#group" if err.start_with?("SKIP")

    assert_includes out, "failed 2 checks: [1] RubyGems gem-server TLS key exchange policy violation", err
    assert_includes out, "[2] RubyGems gem-server TLS certificate signature policy violation"
    assert_match(/group="[^"]+" authenticated=true/, err)
    assert_includes err, "cert_pq=false cert_signature_source=peer_cert authenticated=true"
    assert_includes out, 'events=["b:accept", "b:handshake"]'
  end
end
