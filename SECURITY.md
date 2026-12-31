# Security Policy

This gem is an experimental tool for research and evaluation. It is not intended for production use, and it is not a security enforcement or compliance product. See [Status](README.md#status-experimental) in the README.

## Ordinary bugs

Please report these as public issues. They are fixed in the open and described in the release notes, normally without a security advisory or CVE ID:

- a policy that is not enforced, or a connection that is not reported, as documented
- a runtime or version that behaves differently from the documentation
- misleading output or diagnostics

## Report privately

Please use [GitHub's private vulnerability reporting](https://github.com/gotoken/rubygems-pq-tls-policy/security/advisories/new), before any public disclosure, if if a problem crosses a trust or privilege boundary with a third party. For example:

- a server or network attacker can execute code through this gem
- a server or network attacker can obtain credentials or other private data through this gem
- this gem weakens or bypasses the normal certificate or host name verification

If you are not sure, report it privately. How such a problem is disclosed is decided case by case.

## Scope

When enabled, the gem checks TLS properties of HTTPS connections that RubyGems and Bundler make to gem servers. The README describes what is covered.

It is not a sandbox. It does not restrict network connections made by installed gems, gemspec evaluation, native extension build scripts, RubyGems or Bundler plugins, git, ssh, curl, or other subprocesses.
