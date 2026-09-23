require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  test "home shows the game and GitHub download links" do
    get root_path

    assert_response :success
    assert_select "h1", /Yonder/
    assert_select "h3", text: "macOS"
    assert_select "h3", text: "Windows"
    assert_select "a[href=?]", "https://github.com/anthonyc-r/yonder-download/releases/download/0.0.2/Yonder-macos.zip", text: "Download zip"
    assert_select "a[href=?]", "https://github.com/anthonyc-r/yonder-download/releases/download/0.0.2/Yonder.zip", text: "Download zip"
    assert_no_match(/host port username password/, response.body)
    assert_no_match(/51\.195\.216\.102/, response.body)
    assert_no_match(/Ask the server for actions/, response.body)
  end
end
