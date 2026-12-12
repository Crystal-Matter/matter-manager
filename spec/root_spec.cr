require "./spec_helper"

describe "pages" do
  client = AC::SpecHelper.client

  it "serves the web app as HTML" do
    response = client.get("/")
    response.status_code.should eq 200
    response.headers["Content-Type"].should start_with "text/html"
    response.body.downcase.should start_with "<!doctype html>"
  end

  it "serves the guides as markdown" do
    _user, token = SpecSupport.user("guide-reader")
    response = client.get("/api/guide/manifest", headers: SpecSupport.headers(token))
    response.status_code.should eq 200
    response.headers["Content-Type"].should start_with "text/markdown"
    response.body.should start_with "# The bridge manifest"
  end
end
