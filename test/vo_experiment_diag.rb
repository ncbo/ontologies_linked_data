# THROWAWAY CI EXPERIMENT -- do not merge.
# Measures per-connection cost to the triplestore inside the test container and
# optionally disables Ruby 3.4's Happy Eyeballs v2 (Socket.tcp_fast_fallback).
require 'socket'
require 'net/http'
require 'uri'

module VoDiag
  STATS = Hash.new(0)
  FLAG = File.expand_path('../.fast_fallback_off', __dir__)
  IDENTITY_FLAG = File.expand_path('../.vo_identity', __dir__)

  def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def self.log(msg) = $stdout.puts("VODIAG #{msg}")

  def self.timed(n)
    t = now
    n.times { yield }
    (now - t) * 1000.0 / n
  end

  module ConnectTiming
    private

    def connect
      t = VoDiag.now
      super
    ensure
      STATS[:connects] += 1
      STATS[:connect_s] += VoDiag.now - t
      STATS[:store_connects] += 1 if address == ENV['GOO_HOST']
    end
  end

  # Ask the triplestore (only) not to compress, which keeps Virtuoso's keep-alive working.
  module IdentityEncoding
    def request(req, body = nil, &block)
      req['Accept-Encoding'] = 'identity' if address == ENV['GOO_HOST']
      super
    end
  end

  def self.setup
    if File.exist?(FLAG) && Socket.respond_to?(:tcp_fast_fallback=)
      Socket.tcp_fast_fallback = false
    end
    ff = Socket.respond_to?(:tcp_fast_fallback) ? Socket.tcp_fast_fallback : 'n/a'
    cpu = File.read('/proc/cpuinfo')[/^model name\s*:\s*(.*)$/, 1] rescue '?'
    log "ruby=#{RUBY_VERSION} fast_fallback=#{ff} nproc=#{Etc.nprocessors rescue '?'} cpu=#{cpu.inspect}"
    log "resolv.conf=#{(File.read('/etc/resolv.conf').lines.grep_v(/^#/).map(&:strip).reject(&:empty?).join(' | ') rescue '?')}"
    identity = File.exist?(IDENTITY_FLAG)
    log "store Accept-Encoding: #{identity ? 'identity' : 'Net::HTTP default (gzip)'}"
    microbench
    Net::HTTP.prepend(ConnectTiming)
    Net::HTTP.prepend(IdentityEncoding) if identity
    at_exit do
      log format('suite connects=%d store_connects=%d connect_total=%.1fs avg=%.2fms',
                 STATS[:connects], STATS[:store_connects], STATS[:connect_s], STATS[:connect_s] * 1000.0 / [STATS[:connects], 1].max)
    end
  end

  def self.microbench
    host = ENV['GOO_HOST'] or return
    port = ENV['GOO_PORT'].to_i
    path = ENV['GOO_PATH_QUERY'] || '/sparql'
    uri = URI("http://#{host}:#{port}#{path}?query=#{URI.encode_www_form_component('ASK {}')}")
    log "addrinfo=#{Addrinfo.getaddrinfo(host, port, nil, :STREAM).map(&:ip_address).uniq.inspect}"
    log format('getaddrinfo AF_UNSPEC %.2fms', timed(200) { Addrinfo.getaddrinfo(host, port, nil, :STREAM) })
    log format('getaddrinfo AF_INET   %.2fms', timed(200) { Addrinfo.getaddrinfo(host, port, :INET, :STREAM) })
    log format('TCPSocket.new         %.2fms', timed(200) { TCPSocket.new(host, port).close })
    if Socket.respond_to?(:tcp_fast_fallback=)
      prev = Socket.tcp_fast_fallback
      Socket.tcp_fast_fallback = !prev
      log format('TCPSocket.new fast_fallback=%s %.2fms', !prev, timed(200) { TCPSocket.new(host, port).close })
      Socket.tcp_fast_fallback = prev
    end
    res = Net::HTTP.get_response(uri)
    log "http status=#{res.code} Connection=#{res['Connection'].inspect} Keep-Alive=#{res['Keep-Alive'].inspect}"
    log format('Net::HTTP.get new conn %.2fms', timed(100) { Net::HTTP.get_response(uri) })
    log format('Net::HTTP one session  %.2fms', Net::HTTP.start(host, port) { |h| timed(100) { h.get(uri.request_uri) } })
  rescue StandardError => e
    log "microbench failed: #{e.class}: #{e.message}"
  end
end

require 'etc'
VoDiag.setup
