# frozen_string_literal: true

module PocEntry
  # A strict parser for the policy format. `require "json"` would activate the
  # default json gem before Bundler has chosen the project's version. Stricter
  # than JSON: integers only, no string escapes, no duplicate keys.
  module Json
    class Error < StandardError; end

    TOKEN = /\G[ \t\r\n]*(?:([{}\[\]:,])|"([^"\\\x00-\x1f]*)"|(-?(?:0|[1-9][0-9]*))(?![0-9.eE])|(true|false|null))/
    WORDS = { "true" => true, "false" => false, "null" => nil }.freeze

    module_function

    def parse(text)
      text = text.dup.force_encoding(Encoding::UTF_8)
      raise Error, "not UTF-8" unless text.valid_encoding?

      tokens = []
      position = 0
      while (match = TOKEN.match(text, position))
        position = match.end(0)
        tokens << if match[1] then match[1].to_sym
                  elsif match[2] then match[2]
                  elsif match[3] then Integer(match[3], 10)
                  else WORDS.fetch(match[4])
                  end
      end
      raise Error, "unexpected input" unless text.byteslice(text[0, position].bytesize..).match?(/\A[ \t\r\n]*\z/)

      result = value(tokens, 0)
      raise Error, "trailing data" unless tokens.empty?

      result
    end

    def value(tokens, depth)
      raise Error, "too deep or too short" if tokens.empty? || depth > 8

      case (token = tokens.shift)
      when :"{" then object(tokens, depth)
      when :"[" then list(tokens, :"]") { value(tokens, depth + 1) }
      when Symbol then raise Error, "unexpected punctuation"
      else token
      end
    end

    def object(tokens, depth)
      pairs = list(tokens, :"}") do
        key = tokens.shift
        raise Error, "expected a key and a colon" unless key.is_a?(String) && tokens.shift == :":"

        [key, value(tokens, depth + 1)]
      end
      raise Error, "duplicate key" unless pairs.map(&:first).uniq.size == pairs.size

      pairs.to_h
    end

    def list(tokens, close)
      items = []
      return items if tokens.first == close && tokens.shift

      loop do
        items << yield
        case tokens.shift
        when close then return items
        when :"," then next
        else raise Error, "expected a comma or a closing bracket"
        end
      end
    end
  end
end
