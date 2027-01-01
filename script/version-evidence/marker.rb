# frozen_string_literal: true

# Installed only in the evidence images, as rubygems/defaults/operating_system:
# records which RubyGems and Bundler each Ruby process actually loads. Bundler
# is noted when its module body closes, so any copy counts, wherever it is from.
if File.directory?("/evidence")
  seen = {}
  note = lambda do |what|
    next if seen[what]

    seen[what] = true
    File.write("/evidence/loaded.tsv", "#{Process.pid}\t#{Dir.pwd}\t#{what}\n", mode: "a")
  end
  note.call("rubygems #{Gem::VERSION}")
  TracePoint.new(:end) do |tp|
    note.call("bundler #{Bundler::VERSION}") if tp.self.to_s == "Bundler" && defined?(Bundler::VERSION)
  end.enable
end
