# frozen_string_literal: true

require "socket"

# A plain HTTP proxy that only understands CONNECT and records the targets.
class PoCConnectProxy
  attr_reader :port, :connects

  def initialize
    @connects = []
    @tcp = TCPServer.new("127.0.0.1", 0)
    @port = @tcp.addr[1]
    @thread = Thread.new do
      loop { Thread.new(@tcp.accept) {|client| tunnel(client) } }
    rescue IOError, Errno::EBADF
      nil
    end
  end

  def close
    @thread.kill
    @tcp.close
  end

  private

  def tunnel(client)
    target = client.gets.split[1]
    nil while (line = client.gets) && line != "\r\n"
    @connects << target
    host, port = target.split(":")
    upstream = TCPSocket.new(host, port.to_i)
    client.write("HTTP/1.1 200 Connection established\r\n\r\n")
    [[client, upstream], [upstream, client]].map do |from, to|
      Thread.new do
        loop { to.write(from.readpartial(16_384)) }
      rescue StandardError
        nil
      ensure
        to.close_write rescue nil # rubocop:disable Style/RescueModifier
      end
    end.each(&:join)
  rescue StandardError
    nil
  ensure
    client.close rescue nil # rubocop:disable Style/RescueModifier
  end
end
