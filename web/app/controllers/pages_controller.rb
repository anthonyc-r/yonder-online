class PagesController < ApplicationController
  def home
    @releases = ClientRelease.all
  end
end
