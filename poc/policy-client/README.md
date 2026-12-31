# Policy enforcement in the shared HTTPS code (PoC for #28)

Early version: API first, findings follow.

## API

Patch: `rubygems.patch`, against RubyGems master `28f0c18b9b24c9234c27070268f19901bea0d52e`.

```ruby
require "rubygems/tls_policy"            # never loaded unless a caller asks
policy  = Gem::TLSPolicy.new(JSON.parse(text))   # strict; raises Gem::TLSPolicy::InvalidError
results = Gem::TLSPolicy::Results.new            # optional shared, thread-safe list

Gem::RemoteFetcher.new(proxy, nil, {}, tls_policy: policy, tls_results: results)
Bundler::Fetcher::ConnectionPools.new(size:, timeout:, tls_policy: policy, tls_results: results)
Bundler::Fetcher.new(remote, tls_policy: policy, tls_results: results)   # forwards to both of the above

results.to_a      # frozen result hashes (poc/policy-format), one per handshake
fetcher.tls_results   # the list in use (created when none was passed)
```

A rejected handshake raises `Gem::TLSPolicy::ViolationError` (`#result`), after the result was recorded and the socket closed.
