# frozen_string_literal: true

# A LIBRARY caller of Gem::RemoteFetcher hands over data explicitly. No
# environment variable or configuration file is read for it.
require_relative "../lib/poc_entry"
require "rubygems/remote_fetcher"

PocEntry.use({ "version" => 1,
               "key_exchange" => { "allowed_groups" => ["X25519MLKEM768"],
                                   "on_mismatch" => "report", "on_unavailable" => "report" } })
Gem::RemoteFetcher.fetcher.fetch_path(ARGV.fetch(0, "https://rubygems.org/versions"))
