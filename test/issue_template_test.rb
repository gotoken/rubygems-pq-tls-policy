# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

# In a subprocess, because it defines a stand-in for Bundler.
class IssueTemplateTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  def run_script(body)
    Open3.capture2e({ "RUBYOPT" => nil, "BUNDLER_SETUP" => nil }, RbConfig.ruby, "-I#{LIB}", "-e", <<~RUBY)
      require "rubygems_pq_tls_policy"
      #{body}
    RUBY
  end

  def test_policy_error_on_connect_turns_off_bundlers_error_report
    output, status = run_script(<<~RUBY)
      module Bundler
        module FriendlyErrors
          def self.disable!; @disabled = true; end
          def self.disabled?; @disabled == true; end
        end
      end
      class Connection
        def connect; raise Gem::PqTlsPolicy::Violation, "not allowed"; end
        prepend Gem::PqTlsPolicy::PerConnectionCheck
      end
      begin
        Connection.new.send(:connect)
      rescue Gem::PqTlsPolicy::Violation => e
        puts "\#{e.message} disabled=\#{Bundler::FriendlyErrors.disabled?}"
      end
    RUBY

    assert status.success?, output
    assert_equal "not allowed disabled=true\n", output
  end

  def test_nothing_happens_without_bundler
    output, status = run_script("p Gem::PqTlsPolicy.skip_bundler_issue_template")

    assert status.success?, output
    assert_equal "nil\n", output
  end
end
