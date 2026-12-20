require "./spec_helper"

module App
  describe "access" do
    client = AC::SpecHelper.client

    admin, admin_token = FIRST_ADMIN
    viewer, viewer_token = SpecSupport.user("second")

    it "makes the first person to sign in the admin, and everyone after them wait" do
      admin.role.should eq User::Role::Admin
      newcomer, _token = SpecSupport.user("newcomer", nil)
      newcomer.role.should eq User::Role::Pending
    end

    it "shows pending people nothing until an admin lets them in" do
      newcomer, token = SpecSupport.user("waiting", nil)
      headers = SpecSupport.headers(token)
      current = client.get("/api/users/current", headers: headers)
      current.status_code.should eq 200
      JSON.parse(current.body)["role"].should eq "pending"
      {"/api/bridges", "/api/updates", "/api/backups", "/api/tokens", "/api/guide/manifest", "/api/users"}.each do |path|
        client.get(path, headers: headers).status_code.should eq 403
      end

      admin_headers = SpecSupport.headers(admin_token)
      client.patch("/api/users/#{newcomer.id}", headers: admin_headers, body: {role: "viewer"}.to_json).status_code.should eq 200
      client.get("/api/bridges", headers: headers).status_code.should eq 200
      client.patch("/api/users/#{newcomer.id}", headers: admin_headers, body: {role: "pending"}.to_json).status_code.should eq 200
      client.get("/api/bridges", headers: headers).status_code.should eq 403
      # MCP clients are let in by this route
      client.get("/api/users/access", headers: headers).status_code.should eq 403
      client.get("/api/users/access", headers: admin_headers).status_code.should eq 204
    end

    it "requires signing in" do
      response = client.get("/api/bridges", headers: SpecSupport.headers)
      response.status_code.should eq 401
      client.get("/api/users/current", headers: SpecSupport.headers("mm_wrong")).status_code.should eq 401
    end

    it "accepts API tokens" do
      response = client.get("/api/users/current", headers: SpecSupport.headers(viewer_token))
      response.status_code.should eq 200
      JSON.parse(response.body)["role"].should eq "viewer"
    end

    it "stops viewers making changes" do
      body = {repository: "Crystal-Matter/daikin_ac-matter"}.to_json
      response = client.post("/api/bridges", headers: SpecSupport.headers(viewer_token), body: body)
      response.status_code.should eq 403
      client.get("/api/users", headers: SpecSupport.headers(viewer_token)).status_code.should eq 403
    end

    it "lets admins change roles, but keeps one admin" do
      headers = SpecSupport.headers(admin_token)
      response = client.patch("/api/users/#{viewer.id}", headers: headers, body: {role: "admin"}.to_json)
      response.status_code.should eq 200
      client.patch("/api/users/#{viewer.id}", headers: headers, body: {role: "viewer"}.to_json).status_code.should eq 200

      # other spec files sign in admins too, demote them so `admin` is the last one
      others = User.all.select { |user| user.admin? && user.id != admin.id }
      others.each { |user| User.update_role(user.id, User::Role::Viewer) }
      begin
        response = client.patch("/api/users/#{admin.id}", headers: headers, body: {role: "viewer"}.to_json)
        response.status_code.should eq 409
      ensure
        others.each { |user| User.update_role(user.id, User::Role::Admin) }
      end
    end

    it "doesn't let a token create tokens" do
      response = client.post("/api/tokens", headers: SpecSupport.headers(admin_token), body: {name: "more"}.to_json)
      response.status_code.should eq 403
    end

    it "signs in as a developer when that's enabled" do
      response = client.post("/auth/developer", headers: SpecSupport.headers, body: {name: "Dev"}.to_json)
      response.status_code.should eq 200
      response.headers["Set-Cookie"]?.should_not be_nil
      JSON.parse(response.body)["role"].should eq "pending"
    end
  end
end
