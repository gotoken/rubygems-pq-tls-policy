# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"
require "rubygems_pq_tls_policy/binstub"

class BinstubTest < Minitest::Test
  Binstub = Gem::PqTlsPolicy::Binstub

  def in_dir
    Dir.mktmpdir("pq bundle") { |dir| yield dir, File.join(dir, "bundle") }
  end

  def test_writes_an_executable_marked_binstub
    in_dir do |dir, target|
      assert_equal target, Binstub.write(dir)
      assert_equal 0o755, File.stat(target).mode & 0o777
      assert_equal "#!/usr/bin/env ruby\n", File.readlines(target).first
      assert Binstub.ours?(target)
      assert_equal ["bundle"], Dir.children(dir)
    end
  end

  def test_replaces_its_own_binstub
    in_dir do |dir, target|
      Binstub.write(dir)
      File.write(target, File.read(target) + "# stale\n")
      Binstub.write(dir)

      assert_equal Binstub::SCRIPT, File.read(target)
      assert_equal ["bundle"], Dir.children(dir)
    end
  end

  def test_refuses_a_file_it_did_not_write
    in_dir do |dir, target|
      File.write(target, "#!/bin/sh\n")
      error = assert_raises(Binstub::Refused) { Binstub.write(dir) }

      assert_includes error.message, "was not written by pq-bundle-binstub"
      assert_equal "#!/bin/sh\n", File.read(target)
    end
  end

  def test_refuses_a_symbolic_link_even_to_its_own_binstub
    in_dir do |dir, target|
      Dir.mktmpdir do |other|
        ours = Binstub.write(other)
        File.symlink(ours, target)

        assert_raises(Binstub::Refused) { Binstub.write(dir) }
        assert File.symlink?(target)
      end
    end
  end

  def test_refuses_a_directory_named_bundle_and_a_missing_directory
    in_dir do |dir, target|
      Dir.mkdir(target)
      assert_raises(Binstub::Refused) { Binstub.write(dir) }
      assert_raises(Binstub::Refused) { Binstub.write(File.join(dir, "missing")) }
    end
  end

  def test_binstub_does_not_start_bundler_without_the_gem
    in_dir do |dir, target|
      Binstub.write(dir)
      env = { "GEM_HOME" => dir, "GEM_PATH" => dir, "RUBYOPT" => nil }
      out, err, status = Open3.capture3(env, RbConfig.ruby, target, "--version")

      skip "rubygems-pq-tls-policy is installed as a default gem here" if status.success?
      assert_equal 1, status.exitstatus
      assert_empty out
      assert_includes err, "Bundler was not started"
    end
  end

  def test_command_reports_a_refusal
    in_dir do |dir, target|
      File.write(target, "mine\n")
      exe = File.expand_path("../exe/pq-bundle-binstub", __dir__)
      _out, err, status = Open3.capture3(RbConfig.ruby, exe, dir)

      assert_equal 1, status.exitstatus
      assert_includes err, "not replacing it"
    end
  end
end
