require "test_helper"

class ClientReleaseTest < ActiveSupport::TestCase
  test "lists macOS and Windows packages" do
    ids = ClientRelease.all.map(&:id)
    assert_equal [ :macos, :windows ], ids
  end

  test "points at the public GitHub release assets" do
    macos, windows = ClientRelease.all

    assert_equal "https://github.com/anthonyc-r/yonder-download/releases/download/0.0.2/Yonder-macos.zip", macos.url
    assert_equal "https://github.com/anthonyc-r/yonder-download/releases/download/0.0.2/Yonder.zip", windows.url
  end
end
