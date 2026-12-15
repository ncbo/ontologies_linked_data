# THROWAWAY CI EXPERIMENT -- do not merge.
# Compares Virtuoso SPARQL query cost with gzip negotiated (Net::HTTP default; Virtuoso
# then closes the connection after each response) vs Accept-Encoding: identity
# (keep-alive works). Ruby 3.4's tcp_fast_fallback is off throughout, so the slow
# connect path is out of the picture.
#
#   ruby vo_gzip_bench.rb load               # load data, print wire sizes
#   ruby vo_gzip_bench.rb gzip|identity|identity_newconn
require 'net/http'
require 'socket'
require 'uri'
require 'json'

Socket.tcp_fast_fallback = false if Socket.respond_to?(:tcp_fast_fallback=)

HOST = ENV.fetch('VO_HOST', 'vobench-vo')
PORT = ENV.fetch('VO_PORT', '8890').to_i
GRAPH = 'http://bench.example/graph'
TRIPLES = ENV.fetch('BENCH_TRIPLES', '100000').to_i
# result rows => repetitions
SIZES = { 1 => 400, 100 => 300, 1_000 => 100, 10_000 => 20, 100_000 => 5 }.freeze
HEADERS = { 'Content-Type' => 'application/x-www-form-urlencoded',
            'Accept' => 'application/sparql-results+json' }.freeze

def query(rows) = "SELECT ?s ?p ?o WHERE { GRAPH <#{GRAPH}> { ?s ?p ?o } } LIMIT #{rows}"
def form(q) = URI.encode_www_form(query: q)
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)

def load_data
  http = Net::HTTP.new(HOST, PORT)
  http.read_timeout = 600
  batch = 1_000
  (0...TRIPLES).each_slice(batch) do |ids|
    body = ids.map do |i|
      "<http://bench.example/concept/#{i}> <http://www.w3.org/2004/02/skos/core#prefLabel> " \
        "\"Preferred label for benchmark concept number #{i}, with a little extra text\"@en ."
    end.join("\n")
    upd ="INSERT DATA { GRAPH <#{GRAPH}> { #{body} } }"
    res = http.post('/sparql', URI.encode_www_form(update: upd), HEADERS)
    abort "load failed: #{res.code} #{res.body[0, 300]}" unless res.code == '200'
  end
  res = http.post('/sparql', form("SELECT (COUNT(*) AS ?n) WHERE { GRAPH <#{GRAPH}> { ?s ?p ?o } }"), HEADERS)
  n = JSON.parse(res.body).dig('results', 'bindings', 0, 'n', 'value')
  puts "BENCH loaded triples=#{n}"
  SIZES.each_key do |rows|
    sizes = %w[gzip identity].map do |enc|
      Net::HTTP.start(HOST, PORT) do |h|
        # Setting Accept-Encoding explicitly turns off Net::HTTP's transparent decoding,
        # so body.bytesize is the size on the wire.
        r = h.post('/sparql', form(query(rows)), HEADERS.merge('Accept-Encoding' => enc))
        [enc, r.body.bytesize, r['Content-Encoding'] || '-']
      end
    end
    puts format('BENCH wire rows=%-6d gzip=%9d B (%s)  identity=%9d B  ratio=%.1fx',
                rows, sizes[0][1], sizes[0][2], sizes[1][1], sizes[1][1].to_f / sizes[0][1])
  end
end

def run(mode)
  conns = 0
  counter = Module.new { define_method(:connect) { conns += 1; super() } }
  hdrs = mode.start_with?('identity') ? HEADERS.merge('Accept-Encoding' => 'identity') : HEADERS
  session = Net::HTTP.new(HOST, PORT)
  session.singleton_class.prepend(counter)
  session.start unless mode == 'identity_newconn'
  # warm up the query plans / page cache for this process
  SIZES.each_key { |rows| session.started? ? session.post('/sparql', form(query(rows)), hdrs) : nil }
  conns = 0
  SIZES.each do |rows, reps|
    walls = []
    c0 = cpu
    reps.times do
      t = now
      if mode == 'identity_newconn'
        h = Net::HTTP.new(HOST, PORT)
        h.singleton_class.prepend(counter)
        res = h.start { h.post('/sparql', form(query(rows)), hdrs) }
      else
        res = session.post('/sparql', form(query(rows)), hdrs)
      end
      raise "HTTP #{res.code}" unless res.code == '200'
      res.body.bytesize
      walls << (now - t) * 1000
    end
    c = (cpu - c0) * 1000 / reps
    walls.sort!
    puts format('BENCH mode=%-16s rows=%-6d reps=%-3d median=%8.2fms p90=%8.2fms mean=%8.2fms client_cpu=%7.2fms/req',
                mode, rows, reps, walls[walls.size / 2], walls[(walls.size * 0.9).floor.clamp(0, walls.size - 1)],
                walls.sum / walls.size, c)
  end
  puts "BENCH mode=#{mode} connects=#{conns}"
ensure
  session.finish if session&.started?
end

mode = ARGV[0] or abort 'usage: vo_gzip_bench.rb load|gzip|identity|identity_newconn'
mode == 'load' ? load_data : run(mode)
