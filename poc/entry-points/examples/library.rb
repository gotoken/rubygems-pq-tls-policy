# frozen_string_literal: true

# A library caller of Gem::RemoteFetcher handing over data explicitly.
require_relative "../lib/poc_entry"

PocEntry.configure # user and administrator sources
PocEntry.use({ "version" => 1,
               "key_exchange" => { "allowed_groups" => ["X25519MLKEM768"],
                                   "on_mismatch" => "report", "on_unavailable" => "report" } })
require "rubygems/remote_fetcher"
Gem::RemoteFetcher.fetcher.fetch_path(ARGV.fetch(0, "https://rubygems.org/versions"))
