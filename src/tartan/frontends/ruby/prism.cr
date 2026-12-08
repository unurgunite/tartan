module Tartan::Frontends::Ruby
  # Thin binding to libprism.
  #
  # Only the serializing entry point is bound, and the buffer stays opaque
  # (`pm_buffer_t` has no public layout). Prism's node structs change between
  # releases while the serialized format is versioned, so the tree is read from
  # the buffer in `Serializer` instead of through the C structures.
  @[Link("prism")]
  lib LibPrism
    fun pm_buffer_new : Void*
    fun pm_buffer_free(buffer : Void*) : Void
    fun pm_buffer_value(buffer : Void*) : UInt8*
    fun pm_buffer_length(buffer : Void*) : LibC::SizeT
    fun pm_serialize_parse(buffer : Void*, source : UInt8*, length : LibC::SizeT, data : UInt8*) : Void
  end

  # Parses Ruby source and returns prism's serialized syntax tree.
  module Prism
    extend self

    # The prism release TARTAN is built against. The serialized header carries
    # the same three numbers and a mismatch is an error, not a guess.
    VERSION = "2.2.0"

    def serialize(source : String) : Bytes
      buffer = LibPrism.pm_buffer_new
      raise "prism could not allocate a buffer" if buffer.null?

      begin
        LibPrism.pm_serialize_parse(buffer, source.to_unsafe, source.bytesize, nil)
        length = LibPrism.pm_buffer_length(buffer)
        bytes = Bytes.new(length)
        bytes.copy_from(LibPrism.pm_buffer_value(buffer), length) if length > 0
        bytes
      ensure
        LibPrism.pm_buffer_free(buffer)
      end
    end
  end
end
