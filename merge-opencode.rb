#!/usr/bin/env ruby
# frozen_string_literal: true
#
# merge-opencode.rb — merge the shipped opencode config baseline into the
# bytes of an existing target's opencode.json, staging the result. Ruby
# 2.6+, stdlib JSON and StringScanner only; invoked by the installers as:
#
#   ruby merge-opencode.rb BASELINE SNAPSHOT STAGE
#
#   BASELINE  the repo's baseline.json (regular, non-symlink file)
#   SNAPSHOT  the target's opencode.json bytes, snapshotted by the caller
#   STAGE     the caller's pre-created protected stage (existing regular,
#             non-symlink file); the caller owns the swap into the target
#
# Both documents must be strict UTF-8 JSON objects (an optional leading BOM
# is stripped). A StringScanner lexical guard walks the raw text first —
# strict JSON whitespace, structural punctuation, true/false/null and strict
# numbers outside strings, and whole string tokens recognized by disjoint
# regex branches (plain non-control chars, normal escapes, non-surrogate
# \u escapes, and a high+low surrogate pair as one unit) — so comments, NUL,
# trailing commas, control characters in strings and mispaired surrogates
# are refused at token level, before the parser sees the text (the stdlib
# silently mispairs a high surrogate with any escaped codepoint and accepts
# a lone low surrogate). JSON.parse builds the tree with a duplicate-
# rejecting object_class Hash and a raw-token decimal_class; tiny runtime
# self-probes verify the chosen path carries raw tokens and rejects
# duplicate keys before it is trusted, and emission reuses RawNumber's
# exact token, so numbers never round-trip through a float. The three
# baseline defaults are overwritten, every other top-level key is preserved,
# a managed provider's missing metadata and settings are filled recursively
# (existing values preserved), shipped model IDs are replaced wholesale and
# other model IDs kept. Shape checks test is_a?(Hash) — a present null is a
# present, wrong-shaped container — and diagnostics never echo a key or
# value. A no-op merge reuses the snapshot's bytes; the working tree is a
# plain Hash (the duplicate guard is parse-time only), so by-exact-ID
# replacements never trip it. Nothing is written before every check passes,
# and only the stage is written here.
require 'json'
require 'strscan'

module MergeOpenCode
  class UsageError  < StandardError; end
  class PathError   < StandardError; end
  class EncodeError < StandardError; end
  class ParseError  < StandardError; end
  class DupKeyError < ParseError;    end
  class ShapeError  < StandardError; end
  class NumberError < StandardError; end

  MAX_NESTING = 512
  BOM         = "\uFEFF"
  TOP_KEYS    = ['$schema', 'default_agent', 'model']
  PROBE       = '{"__merge_opencode_probe__":1.5}'
  DUP_PROBE   = '{"__merge_opencode_probe__":1,"__merge_opencode_probe__":2}'
  JSON_NUMBER = /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/

  # A non-integer number token, carried exactly as its raw text; to_json
  # returns the token, so emission reproduces the bytes without a float.
  class RawNumber
    TOKEN = /\A#{JSON_NUMBER}\z/
    attr_reader :raw
    def initialize(raw)
      raise NumberError, 'bad raw number token' unless
        raw.is_a?(String) && TOKEN.match?(raw)
      @raw = raw
    end
    def ==(other); other.is_a?(RawNumber) && other.raw == raw; end
    alias_method :eql?, :==
    def hash; [RawNumber, raw].hash; end
    def to_json(*_args); raw; end
  end

  # Parse-time duplicate guard (the parser's object_class). The merge
  # working tree is rebuilt as plain Hashes (to_plain) before any by-
  # exact-ID replacement writes into it.
  class StrictHash < Hash
    def []=(key, value)
      raise DupKeyError, 'duplicate object key' if key?(key)
      super
    end
  end

  # Lexical guard: token-level strictness only, no grammar parser. A string
  # token is recognized whole by the disjoint branches below; anything else
  # (a comment slash, NUL, a control character in a string, a malformed
  # escape) matches no branch; a closer immediately preceded by a comma is
  # a trailing comma.
  STRING_TOKEN = /"(?:
      [^"\\\x00-\x1f]
    | \\["\\\/bfnrt]
    | \\u(?:[0-9a-cA-Ce-fE-F][0-9a-fA-F]{3}|[Dd][0-7][0-9a-fA-F]{2})
    | \\u[Dd][89AaBb][0-9a-fA-F]{2}\\u[Dd][CcDdEeFf][0-9a-fA-F]{2}
  )*+"/x

  def self.lex_guard!(src)
    sc = StringScanner.new(src)
    prev = nil
    until sc.eos?
      if sc.skip(/[ \t\r\n]+/)
        next
      elsif sc.scan(STRING_TOKEN) || sc.scan(JSON_NUMBER) ||
            sc.scan(/true|false|null/)
        prev = :value
      elsif (c = sc.scan(/[{}\[\],:]/))
        if (c == ']' || c == '}') && prev == :comma
          raise ParseError, 'trailing comma'
        end
        prev = c == ',' ? :comma : :value
      else
        raise ParseError, 'malformed token'
      end
    end
  end

  # Parsing: every permissive flag off. decimal_class and object_class
  # support differ between the stdlib's C and pure Ruby parsers (the C path
  # may bypass the guard's []=), so the usable path is chosen once by
  # probe; if none carries raw tokens and rejects duplicate keys, the merge
  # is refused rather than risk a float round trip or a silent duplicate.
  PARSER_OPTS = {
    :object_class => StrictHash, :decimal_class => RawNumber,
    :max_nesting => MAX_NESTING, :create_additions => false,
    :allow_nan => false, :allow_eof => false, :allow_blank => false,
  }.freeze
  @parser = nil
  @parser_checked = false

  def self.parser
    return @parser if @parser_checked
    @parser_checked = true
    unless JSON.generate({ 'p' => RawNumber.new('1.5e-7') }) == '{"p":1.5e-7}'
      raise NumberError, 'JSON emission does not reproduce raw tokens'
    end
    unless defined?(JSON::Pure::Parser)
      begin
        require 'json/pure'
      rescue LoadError
        nil
      end
    end
    candidates = [lambda { |src| JSON.parse(src, PARSER_OPTS.dup) }]
    if defined?(JSON::Pure::Parser)
      k = JSON::Pure::Parser
      candidates << lambda { |src| k.new(src, PARSER_OPTS.dup).parse }
    end
    candidates.each { |c| if probe_ok?(c) then @parser = c; break end }
    unless @parser
      raise NumberError,
            'no JSON parser carries the required strict support'
    end
    @parser
  end

  def self.probe_ok?(parse)
    probe = parse.call(PROBE)
    probe.is_a?(Hash) &&
      probe['__merge_opencode_probe__'].is_a?(RawNumber) && dup_refused?(parse)
  rescue StandardError
    false
  end

  def self.dup_refused?(parse)
    parse.call(DUP_PROBE)
    false
  rescue StandardError
    true
  end

  def self.parse_strict(src, label)
    lex_guard!(src)
    tree = parser.call(src)
    raise ParseError, "#{label} document is not a JSON object" unless
      tree.is_a?(Hash)
    tree
  rescue JSON::ParserError
    raise ParseError, 'malformed JSON document'
  end

  # Merge: the working tree is a fresh plain Hash at every object; equality
  # is Hash#== recursion over RawNumber#==, so a value the merge would
  # reproduce exactly never counts as a change.
  def self.to_plain(value)
    case value
    when Hash
      out = {}
      value.each { |k, v| out[k] = to_plain(v) }
      out
    when Array
      value.map { |v| to_plain(v) }
    else
      value
    end
  end

  def self.fill_object!(existing, base)
    changed = false
    base.each do |k, dv|
      if existing.key?(k)
        ev = existing[k]
        if dv.is_a?(Hash) && ev.is_a?(Hash)
          changed = true if fill_object!(ev, dv)
        end
      else
        existing[k] = to_plain(dv)
        changed = true
      end
    end
    changed
  end

  def self.merge_provider!(existing, base)
    changed = false
    base.each do |k, dv|
      if !existing.key?(k)
        existing[k] = to_plain(dv)
        changed = true
      elsif k == 'models'
        ev = existing[k]
        dv.each do |mid, dmd|
          next if ev.key?(mid) && ev[mid] == dmd
          ev[mid] = to_plain(dmd)
          changed = true
        end
      elsif k == 'settings'
        changed = true if fill_object!(existing[k], dv)
      end
    end
    changed
  end

  def self.merge_trees(snap_tree, base_tree)
    changed = false
    merged = to_plain(snap_tree)
    base_tree.each do |k, bv|
      if TOP_KEYS.include?(k)
        unless merged.key?(k) && merged[k] == bv
          merged[k] = to_plain(bv)
          changed = true
        end
      elsif k == 'providers'
        if merged.key?('providers')
          ev = merged['providers']
          unless ev == bv
            bv.each do |pid, pblock|
              if !ev.key?(pid)
                ev[pid] = to_plain(pblock)
                changed = true
              elsif merge_provider!(ev[pid], pblock)
                changed = true
              end
            end
          end
        else
          merged['providers'] = to_plain(bv)
          changed = true
        end
      end
    end
    [merged, changed]
  end

  # Shape: managed containers on both sides — the providers container, each
  # managed provider block, its settings and models. Presence, not
  # truthiness, decides: key? plus is_a?(Hash), so a present null is a
  # present, wrong-shaped container. Errors are generic.
  def self.require_object!(value, what)
    raise ShapeError, "#{what} is not an object" unless value.is_a?(Hash)
  end

  def self.check_managed!(block, what)
    require_object!(block, what)
    %w[settings models].each do |ck|
      require_object!(block[ck], "#{what} (#{ck})") if block.key?(ck)
    end
  end

  def self.validate_shapes!(base_tree, snap_tree)
    bp = base_tree['providers']
    if base_tree.key?('providers')
      require_object!(bp, 'the baseline providers container')
      bp.each_value { |p| check_managed!(p, 'a baseline managed provider') }
    end
    return unless bp.is_a?(Hash) && snap_tree.key?('providers')
    sp = snap_tree['providers']
    require_object!(sp, 'the snapshot providers container')
    sp.each do |pid, pv|
      check_managed!(pv, 'a snapshot managed provider') if bp.key?(pid)
    end
  end

  def self.read_document(path, label)
    unless File.file?(path) && !File.symlink?(path)
      raise PathError, "#{label} is not a regular file: #{path}"
    end
    bytes = File.open(path, 'rb') { |f| f.read } || ''
    s = bytes.dup.force_encoding(Encoding::UTF_8)
    unless s.valid_encoding?
      raise EncodeError, "#{label} document is not valid UTF-8"
    end
    s = s[1..-1] if s.start_with?(BOM)
    [s, bytes]
  end

  def self.main(argv)
    if argv.length != 3
      raise UsageError, 'usage: ruby merge-opencode.rb BASELINE SNAPSHOT STAGE'
    end
    baseline_path, snapshot_path, stage_path = argv
    base_src, = read_document(baseline_path, 'baseline')
    snap_src, snap_bytes = read_document(snapshot_path, 'snapshot')
    base_tree = parse_strict(base_src, 'baseline')
    snap_tree = parse_strict(snap_src, 'snapshot')
    validate_shapes!(base_tree, snap_tree)
    merged, changed = merge_trees(snap_tree, base_tree)
    out_bytes = snap_bytes
    if changed
      emitted = JSON.pretty_generate(merged) + "\n"
      out_bytes = emitted == snap_src ? snap_bytes : emitted
    end
    unless File.file?(stage_path) && !File.symlink?(stage_path)
      raise PathError, "stage is not a regular file: #{stage_path}"
    end
    File.open(stage_path, 'wb') do |f|
      f.write(out_bytes)
      f.fsync
    end
  end

  def self.run(argv)
    main(argv)
  rescue UsageError, PathError, EncodeError, ParseError, DupKeyError,
         ShapeError, NumberError => e
    warn "merge-opencode: #{e.message}"
    exit 1
  rescue StandardError, SystemStackError
    warn 'merge-opencode: could not safely read, merge, or stage the config'
    exit 1
  end

  run(ARGV) if $PROGRAM_NAME == __FILE__
end
