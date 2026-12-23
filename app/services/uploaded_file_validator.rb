# frozen_string_literal: true

class UploadedFileValidator
  Result = Data.define(:io, :content_type, :byte_size, :errors) do
    def valid?
      errors.empty?
    end
  end

  def self.call(file, **options)
    new(file, **options).call
  end

  def initialize(
    file,
    allowed_types:,
    max_size:,
    invalid_type_message:,
    max_size_message:,
    empty_message: nil,
    require_readable: false,
    check_size_before_mime: false
  )
    @file = file
    @allowed_types = Array(allowed_types)
    @max_size = max_size
    @invalid_type_message = invalid_type_message
    @max_size_message = max_size_message
    @empty_message = empty_message
    @require_readable = require_readable
    @check_size_before_mime = check_size_before_mime
  end

  def call
    io = unwrap_io
    unless io && (!@require_readable || io.respond_to?(:read))
      return Result.new(io: nil, content_type: nil, byte_size: nil, errors: [ @invalid_type_message ])
    end

    byte_size = extract_byte_size(io)

    if @check_size_before_mime
      size_error = check_size_error(byte_size)
      if size_error
        return Result.new(io: io, content_type: nil, byte_size: byte_size, errors: [ size_error ])
      end

      content_type = detect_content_type(io)
      errors = @allowed_types.include?(content_type) ? [] : [ @invalid_type_message ]
      return Result.new(io: io, content_type: content_type, byte_size: byte_size, errors: errors)
    end

    content_type = detect_content_type(io)
    errors = []
    errors << @invalid_type_message unless @allowed_types.include?(content_type)
    size_error = check_size_error(byte_size)
    errors << size_error if size_error

    Result.new(io: io, content_type: content_type, byte_size: byte_size, errors: errors)
  end

  private

  def unwrap_io
    if @file.respond_to?(:tempfile)
      @file.tempfile
    elsif @file.respond_to?(:to_io)
      @file.to_io
    end
  end

  def extract_byte_size(io)
    if @file.respond_to?(:size)
      @file.size
    elsif io.respond_to?(:size)
      io.size
    end
  end

  def check_size_error(byte_size)
    if @empty_message && (byte_size.nil? || byte_size <= 0)
      @empty_message
    elsif byte_size && byte_size > @max_size
      @max_size_message
    end
  end

  def detect_content_type(io)
    io.rewind if io.respond_to?(:rewind)
    detected = Marcel::MimeType.for(io)
    io.rewind if io.respond_to?(:rewind)
    detected
  end
end
