# frozen_string_literal: true

require "socket"
require "openssl"

# Minimal HTTPS server for tests. It records every completed handshake and
# every HTTP request line, so a test can prove that a rejected connection
# carried no request.
class PoCTLSServer
  attr_reader :port, :handshakes, :requests, :accepts

# routes: { "/path" => [status, headers_hash, body] }; anything else is 404.
  # groups may be an Array of group lists: the n-th accepted connection uses
  # the n-th entry (the last one repeats), to change the server between
  # handshakes of one client connection object.
  def initialize(chain:, extra_chain: nil, groups: nil, min_version: nil, max_version: nil,
                 keep_alive: true, routes: {})
    @routes = routes
    @keep_alive = keep_alive
    @handshakes = []
    @requests = []
    @accepts = 0
    @lock = Mutex.new
    @contexts = (groups.is_a?(Array) ? groups : [groups]).map do |group_list|
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.cert = chain.leaf
      ctx.key = chain.leaf_key
      ctx.extra_chain_cert = extra_chain || [chain.intermediate]
      # Where the server cannot restrict groups, the client cannot observe
      # them either, and the tests expect "unavailable" there.
      ctx.groups = group_list if group_list && ctx.respond_to?(:groups=)
      ctx.min_version = min_version if min_version
      ctx.max_version = max_version if max_version
      ctx.session_id_context = "poc"
      ctx
    end
    @tcp = TCPServer.new("127.0.0.1", 0)
    @port = @tcp.addr[1]
    @thread = Thread.new { accept_loop }
  end

  def url(path = "/")
    "https://localhost:#{@port}#{path}"
  end

  def close
    @thread.kill
    @tcp.close
  rescue StandardError
    nil
  end

  private

  def accept_loop
    loop do
      tcp = @tcp.accept
      ctx = @lock.synchronize { @contexts[[@accepts, @contexts.size - 1].min].tap { @accepts += 1 } }
      sock = OpenSSL::SSL::SSLSocket.new(tcp, ctx)
      sock.sync_close = true
      Thread.new(sock) {|s| serve(s) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(sock)
    sock.accept
    @lock.synchronize do
      @handshakes << { version: sock.ssl_version, resumed: sock.session_reused?,
                       group: (sock.group if sock.respond_to?(:group)) }
    end
    while (line = sock.gets)
      @lock.synchronize { @requests << line.strip }
      nil while (h = sock.gets) && h != "\r\n"
      path = line.split[1]
      status, headers, body = @routes[path] || [404, {}, "not found"]
      headers = { "Content-Length" => body.bytesize.to_s,
                  "Connection" => @keep_alive ? "keep-alive" : "close" }.merge(headers)
      sock.write("HTTP/1.1 #{status} X\r\n" + headers.map {|k, v| "#{k}: #{v}\r\n" }.join + "\r\n" + body)
      break unless @keep_alive
    end
  rescue OpenSSL::SSL::SSLError, SystemCallError, IOError
    nil
  ensure
    begin
      sock.close
    rescue StandardError
      nil
    end
  end
end
