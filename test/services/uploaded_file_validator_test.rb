# frozen_string_literal: true

require "test_helper"

class UploadedFileValidatorTest < ActiveSupport::TestCase
  test "unwraps tempfile, detects MIME type, and rewinds before and after inspection" do
    png_bytes = File.binread(Rails.root.join("test/fixtures/files/sample.png"))

    Tempfile.create([ "sample", ".png" ]) do |tmp|
      tmp.binmode
      tmp.write(png_bytes)
      tmp.flush
      # Position stream away from 0 to verify validator rewinds before Marcel::MimeType.for
      tmp.seek(10)

      uploaded = Struct.new(:tempfile, :size).new(tmp, png_bytes.bytesize)

      result = UploadedFileValidator.call(
        uploaded,
        allowed_types: [ "image/png", "image/jpeg" ],
        max_size: 1.megabyte,
        invalid_type_message: "Icon debe ser PNG o JPG",
        max_size_message: "Icon no debe superar 1 MB"
      )

      assert result.valid?
      assert_empty result.errors
      assert_equal tmp, result.io
      assert_equal "image/png", result.content_type
      assert_equal png_bytes.bytesize, result.byte_size
      assert_equal 0, result.io.pos
      assert_equal png_bytes, result.io.read
    end
  end

  test "unwraps to_io when tempfile is not defined" do
    pdf_bytes = File.binread(Rails.root.join("test/fixtures/files/test.pdf"))

    Tempfile.create([ "sample", ".pdf" ]) do |tmp|
      tmp.binmode
      tmp.write(pdf_bytes)
      tmp.flush
      tmp.seek(5)

      wrapper = Object.new
      wrapper.define_singleton_method(:to_io) { tmp }

      result = UploadedFileValidator.call(
        wrapper,
        allowed_types: "application/pdf",
        max_size: 15.megabytes,
        invalid_type_message: "El archivo debe ser un PDF válido",
        max_size_message: "El archivo PDF no debe superar 15 MB",
        empty_message: "El archivo PDF está vacío",
        require_readable: true,
        check_size_before_mime: true
      )

      assert result.valid?
      assert_empty result.errors
      assert_equal tmp, result.io
      assert_equal "application/pdf", result.content_type
      assert_equal pdf_bytes.bytesize, result.byte_size
      assert_equal 0, result.io.pos
    end
  end

  test "rejects non-file inputs without calling Marcel::MimeType.for" do
    Marcel::MimeType.expects(:for).never

    [ "not-a-file", nil, 123, {} ].each do |invalid_input|
      result = UploadedFileValidator.call(
        invalid_input,
        allowed_types: [ "image/png" ],
        max_size: 5.megabytes,
        invalid_type_message: "Image debe ser PNG o JPG",
        max_size_message: "Image no debe superar 5 MB"
      )

      assert_not result.valid?
      assert_nil result.io
      assert_nil result.content_type
      assert_nil result.byte_size
      assert_equal [ "Image debe ser PNG o JPG" ], result.errors
    end
  end

  test "rejects non-readable IO when require_readable is true without calling Marcel::MimeType.for" do
    Marcel::MimeType.expects(:for).never
    unreadable_io = Object.new
    uploaded = Struct.new(:tempfile, :size).new(unreadable_io, 100)

    result = UploadedFileValidator.call(
      uploaded,
      allowed_types: "application/pdf",
      max_size: 15.megabytes,
      invalid_type_message: "El archivo debe ser un PDF válido",
      max_size_message: "El archivo PDF no debe superar 15 MB",
      empty_message: "El archivo PDF está vacío",
      require_readable: true,
      check_size_before_mime: true
    )

    assert_not result.valid?
    assert_nil result.io
    assert_nil result.content_type
    assert_equal [ "El archivo debe ser un PDF válido" ], result.errors
  end

  test "short-circuits empty file before Marcel::MimeType.for when check_size_before_mime is true" do
    Marcel::MimeType.expects(:for).never

    Tempfile.create([ "empty", ".pdf" ]) do |tmp|
      tmp.flush
      uploaded = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      result = UploadedFileValidator.call(
        uploaded,
        allowed_types: "application/pdf",
        max_size: 15.megabytes,
        invalid_type_message: "El archivo debe ser un PDF válido",
        max_size_message: "El archivo PDF no debe superar 15 MB",
        empty_message: "El archivo PDF está vacío",
        require_readable: true,
        check_size_before_mime: true
      )

      assert_not result.valid?
      assert_nil result.content_type
      assert_equal 0, result.byte_size
      assert_equal [ "El archivo PDF está vacío" ], result.errors
    end
  end

  test "short-circuits oversized file before Marcel::MimeType.for when check_size_before_mime is true" do
    Marcel::MimeType.expects(:for).never

    Tempfile.create([ "oversized", ".pdf" ]) do |tmp|
      tmp.binmode
      tmp.write("plain text over limit")
      tmp.flush
      uploaded = Struct.new(:tempfile, :size).new(tmp, 15.megabytes + 1)

      result = UploadedFileValidator.call(
        uploaded,
        allowed_types: "application/pdf",
        max_size: 15.megabytes,
        invalid_type_message: "El archivo debe ser un PDF válido",
        max_size_message: "El archivo PDF no debe superar 15 MB",
        empty_message: "El archivo PDF está vacío",
        require_readable: true,
        check_size_before_mime: true
      )

      assert_not result.valid?
      assert_nil result.content_type
      assert_equal 15.megabytes + 1, result.byte_size
      assert_equal [ "El archivo PDF no debe superar 15 MB" ], result.errors
    end
  end

  test "collects both MIME and size errors when check_size_before_mime is false" do
    Tempfile.create([ "spoof-big", ".png" ]) do |tmp|
      tmp.write("<svg xmlns='http://www.w3.org/2000/svg'></svg>")
      tmp.flush
      uploaded = Struct.new(:tempfile, :size).new(tmp, 6.megabytes)

      result = UploadedFileValidator.call(
        uploaded,
        allowed_types: [ "image/png", "image/jpeg" ],
        max_size: 5.megabytes,
        invalid_type_message: "Image debe ser PNG o JPG",
        max_size_message: "Image no debe superar 5 MB"
      )

      assert_not result.valid?
      assert_equal "image/svg+xml", result.content_type
      assert_equal 6.megabytes, result.byte_size
      assert_equal [ "Image debe ser PNG o JPG", "Image no debe superar 5 MB" ], result.errors
    end
  end
end
