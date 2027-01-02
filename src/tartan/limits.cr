module Tartan
  # Configurable resource limits with safe defaults.
  #
  # A value of `0` disables a limit.  An unparsable, negative or non-positive
  # value falls back to the default rather than removing the bound.
  module Limits
    extend self

    DEFAULT_MAX_IR_NODES       = 100_000_i64
    DEFAULT_MAX_PROOF_BYTES    = 4_i64 * 1024 * 1024
    DEFAULT_MAX_BATCH_BYTES    = 16_i64 * 1024 * 1024
    DEFAULT_MAX_IMPORT_BYTES   = 4_i64 * 1024 * 1024
    DEFAULT_MAX_IMPORT_ENTRIES = 10_000_i64
    DEFAULT_MAX_TYPE_DEPTH     =     64_i64

    MAX_IR_NODES_ENV       = "TARTAN_MAX_IR_NODES"
    MAX_PROOF_BYTES_ENV    = "TARTAN_MAX_PROOF_BYTES"
    MAX_BATCH_BYTES_ENV    = "TARTAN_MAX_BATCH_BYTES"
    MAX_IMPORT_BYTES_ENV   = "TARTAN_MAX_IMPORT_BYTES"
    MAX_IMPORT_ENTRIES_ENV = "TARTAN_MAX_IMPORT_ENTRIES"
    MAX_TYPE_DEPTH_ENV     = "TARTAN_MAX_TYPE_DEPTH"

    def max_ir_nodes : Int64?
      read_limit(MAX_IR_NODES_ENV, DEFAULT_MAX_IR_NODES)
    end

    def max_proof_bytes : Int64?
      read_limit(MAX_PROOF_BYTES_ENV, DEFAULT_MAX_PROOF_BYTES)
    end

    # A batch holds many small modules, so its byte budget is larger than one
    # proof's.  The largest batch in the repository is under 1 MiB; 16 MiB
    # leaves room for larger projects while still bounding a single Lean run.
    def max_batch_bytes : Int64?
      read_limit(MAX_BATCH_BYTES_ENV, DEFAULT_MAX_BATCH_BYTES)
    end

    def max_import_bytes : Int64?
      read_limit(MAX_IMPORT_BYTES_ENV, DEFAULT_MAX_IMPORT_BYTES)
    end

    def max_import_entries : Int64?
      read_limit(MAX_IMPORT_ENTRIES_ENV, DEFAULT_MAX_IMPORT_ENTRIES)
    end

    def max_type_depth : Int64?
      read_limit(MAX_TYPE_DEPTH_ENV, DEFAULT_MAX_TYPE_DEPTH)
    end

    private def read_limit(name : String, default : Int64) : Int64?
      raw = ENV[name]?
      return default unless raw
      value = raw.to_i64?
      return default unless value
      return if value == 0
      value > 0 ? value : default
    end
  end
end
