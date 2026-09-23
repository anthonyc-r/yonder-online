# Client zips are hosted on the public yonder-download GitHub repo, not this app.
class ClientRelease
  TAG = "0.0.2"
  BASE = "https://github.com/anthonyc-r/yonder-download/releases/download/#{TAG}"

  PLATFORMS = [
    { id: :macos, filename: "Yonder-macos.zip", label: "macOS", hint: "Apple Silicon and Intel" },
    { id: :windows, filename: "Yonder.zip", label: "Windows", hint: "64-bit" }
  ].freeze

  def self.all
    PLATFORMS.map { |attrs| new(**attrs) }
  end

  attr_reader :id, :filename, :label, :hint

  def initialize(id:, filename:, label:, hint:)
    @id = id
    @filename = filename
    @label = label
    @hint = hint
  end

  def url
    "#{BASE}/#{filename}"
  end

  def version
    TAG
  end
end
