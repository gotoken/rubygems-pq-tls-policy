# frozen_string_literal: true

# Raw TLS gem server for coverage scenarios. Usage: ruby server.rb CONFIG.json
#
# Writes one JSON event per line to config["log"]. It never records headers,
# bodies or query strings.

require "json"
require "openssl"
require "socket"

class CoverageServer
  def initialize(config)
    @config = config
    @log = File.open(config.fetch("log"), "a")
    @log.sync = true
    @lock = Mutex.new
    @next_conn = 0
    @handshakes = Hash.new(0)
    @dropped = {}
  end

  def run
    servers = @config.fetch("listeners").map do |listener|
      tcp = TCPServer.new(listener.fetch("bind", "127.0.0.1"), listener.fetch("port"))
      # "plain": true is a listener without TLS; it logs accepts and requests.
      next [tcp, listener, nil, nil] if listener["plain"]

      [tcp, listener, context(listener), listener["groups_after"] && context(listener.merge(listener["groups_after"]))]
    end
    threads = servers.map { |server| Thread.new { accept_loop(*server) } }
    emit("ready")
    threads.each(&:join)
  end

  private

  def emit(event, fields = {})
    line = JSON.generate({ "event" => event, "t" => Process.clock_gettime(Process::CLOCK_REALTIME) }.merge(fields))
    @lock.synchronize { @log.puts(line) }
  end

  def context(listener)
    context = OpenSSL::SSL::SSLContext.new
    context.min_version = OpenSSL::SSL::TLS1_3_VERSION
    certs = OpenSSL::X509::Certificate.load(File.read(listener.fetch("cert")))
    key = OpenSSL::PKey.read(File.read(listener.fetch("key")))
    context.add_certificate(certs.first, key, certs.drop(1))
    context.groups = listener.fetch("groups")
    # SSLSocket#hostname is nil on the server side; this is how SNI is seen.
    context.servername_cb = proc do |socket, name|
      socket.instance_variable_set(:@sni, name)
      nil
    end
    context
  end

  def accept_loop(tcp, listener, context, later_context)
    loop do
      socket = tcp.accept
      conn = @lock.synchronize { @next_conn += 1 }
      emit("accept", "conn" => conn, "listener" => listener["name"], "peer_port" => socket.peeraddr(false)[1])
      # "groups_after": { "n": 1, "groups": "X25519" } changes the listener after n connections.
      count = @lock.synchronize { @handshakes[listener["name"]] += 1 }
      chosen = later_context && count > listener["groups_after"].fetch("n") ? later_context : context
      Thread.new(socket, conn, chosen) { |s, id, ctx| handle(s, id, listener, ctx) }
    end
  end

  def handle(socket, conn, listener, context)
    return serve(socket, conn, listener) unless context

    ssl = OpenSSL::SSL::SSLSocket.new(socket, context)
    ssl.sync_close = true
    begin
      ssl.accept
    rescue StandardError => e
      emit("handshake", "conn" => conn, "listener" => listener["name"], "failure" => "#{e.class}: #{e.message}")
      return
    end
    emit("handshake", "conn" => conn, "listener" => listener["name"], "group" => ssl.group,
      "sni" => ssl.instance_variable_get(:@sni), "resumed" => ssl.session_reused?)
    serve(ssl, conn, listener)
  rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
    # The client went away.
  ensure
    begin
      (ssl || socket).close
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
      nil
    end
    emit("close", "conn" => conn)
  end

  def serve(ssl, conn, listener)
    while (request_line = ssl.gets)
      method, target, = request_line.split(" ")
      break unless target
      headers = {}
      while (line = ssl.gets) && line != "\r\n"
        name, value = line.split(":", 2)
        headers[name.downcase] = value.to_s.strip
      end
      path = target.sub(%r{\Ahttps?://[^/]+}, "").split("?", 2).first.to_s
      emit("request", "conn" => conn, "listener" => listener["name"], "method" => method, "path" => path)
      read_body(ssl, headers)
      return if drop?(listener)

      close = listener["close_after_response"] || headers["connection"].to_s.casecmp?("close")
      respond(ssl, listener, method, path, headers, close)
      break if close
    end
  end

  # "drop_once": true closes the first request's connection without a response.
  def drop?(listener)
    return false unless listener["drop_once"]

    @lock.synchronize do
      next false if @dropped[listener["name"]]

      @dropped[listener["name"]] = true
    end
  end

  def read_body(ssl, headers)
    if headers["expect"].to_s.casecmp?("100-continue")
      ssl.write("HTTP/1.1 100 Continue\r\n\r\n")
    end
    if headers["transfer-encoding"].to_s.include?("chunked")
      while (size = ssl.gets.to_s.to_i(16)) > 0
        ssl.read(size + 2)
      end
      ssl.gets
    else
      length = headers["content-length"].to_i
      ssl.read(length) if length > 0
    end
  end

  def respond(ssl, listener, method, path, headers, close)
    redirect = listener["redirect"]
    if !authorized?(listener["require_auth"], headers["authorization"])
      reply(ssl, "401 Unauthorized", method, "unauthorized\n", close, "WWW-Authenticate" => "Basic realm=\"fixture\"")
    elsif redirect && path.match?(Regexp.new(redirect.fetch("match", "^/")))
      reply(ssl, "302 Found", method, "", close, "Location" => redirect.fetch("to") + path)
    elsif method == "POST" && path == "/api/v1/gems"
      reply(ssl, "200 OK", method, "Successfully registered gem\n", close)
    elsif (file = lookup(listener, path))
      reply(ssl, "200 OK", method, File.binread(file), close, "Content-Type" => "application/octet-stream")
    else
      reply(ssl, "404 Not Found", method, "not found\n", close)
    end
  end

  # require_auth is the expected "user:password"; neither side of the
  # comparison is logged.
  def authorized?(expected, given)
    !expected || given == "Basic #{[expected].pack('m0')}"
  end

  def lookup(listener, path)
    return unless listener["root"] && !path.include?("..")

    file = File.join(listener["root"], path)
    file if File.file?(file)
  end

  def reply(ssl, status, method, body, close, headers = {})
    head = +"HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\n"
    headers.each { |name, value| head << "#{name}: #{value}\r\n" }
    head << "Connection: close\r\n" if close
    head << "\r\n"
    head << body.b unless method == "HEAD"
    ssl.write(head)
  end
end

if $PROGRAM_NAME == __FILE__
  trap("TERM") { exit }
  CoverageServer.new(JSON.parse(File.read(ARGV.fetch(0)))).run
end
