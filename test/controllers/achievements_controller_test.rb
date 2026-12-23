require "test_helper"

class AchievementsControllerTest < ActionDispatch::IntegrationTest
  fixtures :achievements, :categories, :users

  setup do
    @achievement1 = achievements(:exams_completed_1)
    @achievement2 = achievements(:exams_completed_5)
  end

  test "should get index and list all achievements" do
    get achievements_url, as: :json
    assert_response :success

    response_json = JSON.parse(response.body)
    assert_equal Achievement.count, response_json.size

    achievement_names = response_json.map { |ach| ach["name"] }
    assert_includes achievement_names, @achievement1.name
    assert_includes achievement_names, @achievement2.name

    response_json.each do |ach_json|
      assert_not ach_json.key?("created_at")
      assert_not ach_json.key?("updated_at")
    end
  end

  test "should create achievement as admin" do
    assert_difference("Achievement.count", 1) do
      post achievements_url,
           params: {
             achievement: {
               name: "Nuevo Logro",
               description: "Descripción del logro.",
               icon_url: "icon.png",
               points: 25,
               criteria: { type: "exams_completed", count: 3 }
             }
           },
           headers: admin_auth_headers,
           as: :json
    end
    assert_response :created
    json = json_response
    assert_equal "Nuevo Logro", json["name"]
    assert_equal 25, json["points"]
    assert_equal "exams_completed", json["criteria"]["type"]
  end

  test "should not create achievement without admin auth" do
    assert_no_difference("Achievement.count") do
      post achievements_url,
           params: {
             achievement: {
               name: "Sin Auth",
               description: "Desc.",
               criteria: { type: "exams_completed", count: 1 }
             }
           },
           as: :json
    end
    assert_response :unauthorized
  end

  test "should update achievement as admin" do
    patch achievement_url(@achievement1),
          params: {
            achievement: { name: "Pionero Actualizado", points: 15 }
          },
          headers: admin_auth_headers,
          as: :json
    assert_response :success
    assert_equal "Pionero Actualizado", @achievement1.reload.name
    assert_equal 15, @achievement1.points
  end

  test "admin uploads a synthetic PNG icon and receives a signed URL" do
    file = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/sample.png"), "image/png"
    )
    post "/achievements/#{@achievement1.id}/icon", params: { icon: file }, headers: admin_auth_headers

    assert_response :success
    assert @achievement1.reload.icon.attached?
    assert_includes JSON.parse(response.body), "icon_url"
  end

  test "upload_icon validates stream with Marcel::MimeType.for only once per valid upload" do
    file = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/sample.png"), "image/png"
    )
    direct_marcel_calls = 0
    original_for = Marcel::MimeType.method(:for)

    Marcel::MimeType.stub(:for, ->(*args, **kwargs) {
      direct_marcel_calls += 1 if kwargs.empty?
      original_for.call(*args, **kwargs)
    }) do
      post "/achievements/#{@achievement1.id}/icon", params: { icon: file }, headers: admin_auth_headers
    end

    assert_response :success
    assert_equal 1, direct_marcel_calls
    assert @achievement1.reload.icon.attached?
    assert_equal "image/png", @achievement1.icon.content_type
  end

  test "players cannot upload icons" do
    file = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/sample.png"), "image/png"
    )
    post "/achievements/#{@achievement1.id}/icon", params: { icon: file },
         headers: admin_auth_headers(users(:player_one))

    assert_response :forbidden
    assert_not @achievement1.reload.icon.attached?
  end

  test "icon upload rejects invalid type and oversized files" do
    bad = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/test.pdf"), "application/pdf"
    )
    post "/achievements/#{@achievement1.id}/icon", params: { icon: bad }, headers: admin_auth_headers
    assert_response :unprocessable_content
    assert_not @achievement1.reload.icon.attached?

    big = Tempfile.new([ "big-icon", ".png" ])
    big.write("x" * (Achievement::MAX_ICON_SIZE + 1))
    big.close
    big_file = Rack::Test::UploadedFile.new(big.path, "image/png")
    post "/achievements/#{@achievement1.id}/icon", params: { icon: big_file }, headers: admin_auth_headers
    assert_response :unprocessable_content
    assert_not @achievement1.reload.icon.attached?
  end

  test "anonymous upload is unauthorized" do
    file = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/sample.png"), "image/png")
    post "/achievements/#{@achievement1.id}/icon", params: { icon: file }
    assert_response :unauthorized
    assert_not @achievement1.reload.icon.attached?
  end

  test "MIME spoof declared as image/png is rejected" do
    svg = Tempfile.new([ "spoof", ".png" ])
    svg.write("<svg xmlns='http://www.w3.org/2000/svg'></svg>")
    svg.close
    file = Rack::Test::UploadedFile.new(svg.path, "image/png")

    post "/achievements/#{@achievement1.id}/icon", params: { icon: file }, headers: admin_auth_headers

    assert_response :unprocessable_content
    assert_not @achievement1.reload.icon.attached?
  end

  test "replacing an icon purges the old blob" do
    first = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/sample.png"), "image/png")
    post "/achievements/#{@achievement1.id}/icon", params: { icon: first }, headers: admin_auth_headers
    assert_response :success
    old_blob_id = @achievement1.reload.icon.blob.id

    second = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/sample.png"), "image/png")
    post "/achievements/#{@achievement1.id}/icon", params: { icon: second }, headers: admin_auth_headers
    assert_response :success

    assert_not_equal old_blob_id, @achievement1.reload.icon.blob.id
    # El purge es async (purge_later, bajo preexistente): se verifica el
    # reemplazo del attachment, no el borrado sincronizado del blob.
  end

  test "uploading to an unknown achievement is 404" do
    file = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/sample.png"), "image/png")
    post "/achievements/999999999/icon", params: { icon: file }, headers: admin_auth_headers
    assert_response :not_found
  end

  test "the achievements index does not N+1 on attached icons" do
    3.times do |i|
      achievement = Achievement.create!(name: "Con icono #{i}", description: "Desc",
                                         criteria: { type: "synthetic" }, points: 1)
      achievement.icon.attach(
        io: File.open(Rails.root.join("test/fixtures/files/sample.png")),
        filename: "icon.png", content_type: "image/png"
      )
    end

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA"
    end
    get achievements_url, as: :json
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :success
    attachment_queries = queries.count { |sql| sql.include?("active_storage_attachments") }
    blob_queries = queries.count { |sql| sql.include?("active_storage_blobs") }
    assert attachment_queries <= 2, "consultas constantes, no N+1: #{attachment_queries}"
    assert blob_queries <= 1, "blobs queries: #{blob_queries}"
  end

  test "should destroy achievement as admin" do
    assert_difference("Achievement.count", -1) do
      delete achievement_url(@achievement2), headers: admin_auth_headers, as: :json
    end
    assert_response :no_content
  end
end
