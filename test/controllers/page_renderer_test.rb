# frozen_string_literal: true

require "test_helper"

# An app can draw Aikotoba's pages its own way: page_renderer names a method of its
# ApplicationController (parent_controller), called for every page instead of render.
class PageRendererTest < ActionDispatch::IntegrationTest
  PAGE_VARIABLES = {
    "aikotoba/sessions/new" => :@account,
    "aikotoba/accounts/new" => :@account,
    "aikotoba/confirms/new" => :@account,
    "aikotoba/unlocks/new" => :@account,
    "aikotoba/recoveries/new" => :@account,
    "aikotoba/recoveries/edit" => :@account,
    "aikotoba/two_factors/new" => :@two_factor_strategy,
    "aikotoba/totps/show" => :@credential
  }.freeze

  def setup
    ActionController::Base.allow_forgery_protection = false
    Aikotoba.config.confirmable = true
    Aikotoba.config.lockable = true
    Aikotoba.config.recoverable = true
    Aikotoba.config.page_renderer = :render_page_as_json
    @account = Aikotoba::Account.create_by!(attributes: {email: "email@example.com", password: "password"})
    @account.update!(confirmed: true)

    ApplicationController.class_eval do
      private

      def render_page_as_json(page, status: :ok, **)
        variable = instance_variable_get(PAGE_VARIABLES.fetch(page))
        render json: {page: page, scope: aikotoba_scope, variable: variable.class.name, messages: [notice, alert].compact}, status: status
      end

      # NOTE: The README's example ("Change how the pages are drawn"). Keep the two in step.
      def render_aikotoba_page(page, **options)
        if page == "aikotoba/sessions/new" && aikotoba_scope.admin?
          render "admin/sign_in", layout: "application", **options
        else
          render page, **options
        end
      end
    end
  end

  def teardown
    ApplicationController.send(:remove_method, :render_page_as_json)
    ApplicationController.send(:remove_method, :render_aikotoba_page)
  end

  def assert_page(page, status: :ok, variable: "Aikotoba::Account", messages: [])
    assert_response status
    assert_equal({"page" => page, "scope" => "default", "variable" => variable, "messages" => messages}, response.parsed_body)
  end

  def sign_in_with_password
    post aikotoba.create_session_path, params: {account: {email: @account.email, password: "password"}}
  end

  test "the sign in page, and again after a failure" do
    get aikotoba.new_session_path
    assert_page "aikotoba/sessions/new"

    post aikotoba.create_session_path, params: {account: {email: @account.email, password: "wrong"}}
    assert_page "aikotoba/sessions/new", status: :unprocessable_entity, messages: [I18n.t(".aikotoba.messages.authentication.failed")]
  end

  test "the sign up page, and again after a failure" do
    get aikotoba.new_account_path
    assert_page "aikotoba/accounts/new"

    post aikotoba.create_account_path, params: {account: {email: "", password: ""}}
    assert_page "aikotoba/accounts/new", status: :unprocessable_entity, messages: [I18n.t(".aikotoba.messages.registration.failed")]
  end

  test "the pages that request a token email" do
    get aikotoba.new_confirmation_token_path
    assert_page "aikotoba/confirms/new"

    get aikotoba.new_unlock_token_path
    assert_page "aikotoba/unlocks/new"

    get aikotoba.new_recovery_token_path
    assert_page "aikotoba/recoveries/new"
  end

  test "the password reset page, and again after a failure" do
    Aikotoba::Account::Recovery.create_token!(account: @account, notify: false)
    token = @account.reload.recovery_token.token

    get aikotoba.edit_account_password_path(token: token)
    assert_page "aikotoba/recoveries/edit"

    patch aikotoba.update_account_password_path(token: token), params: {account: {password: ""}}
    assert_page "aikotoba/recoveries/edit", status: :unprocessable_entity, messages: [I18n.t(".aikotoba.messages.recovery.failed")]
  end

  test "the two-factor page, and again after a wrong code" do
    Aikotoba.default_scope[:two_factor_strategies] = [:email_otp]
    sign_in_with_password

    get aikotoba.new_two_factor_path
    assert_page "aikotoba/two_factors/new", variable: "String", messages: [I18n.t(".aikotoba.messages.two_factor.required")]

    post aikotoba.create_two_factor_path, params: {two_factor: {code: "wrong"}}
    assert_page "aikotoba/two_factors/new", status: :unprocessable_entity, variable: "String", messages: [I18n.t(".aikotoba.messages.two_factor.failed")]
  end

  test "the TOTP page, and again after a wrong code to turn it on or off" do
    sign_in_with_password
    Aikotoba.default_scope[:two_factor_strategies] = [:totp, :email_otp]
    failure = {status: :unprocessable_entity, messages: [I18n.t(".aikotoba.messages.totp.failed")]}
    credential_class = "Aikotoba::Account::TwoFactor::TotpCredential"

    get aikotoba.two_factor_totp_path
    assert_page "aikotoba/totps/show", variable: credential_class, messages: [I18n.t(".aikotoba.messages.authentication.success")]

    post aikotoba.create_two_factor_totp_path, params: {totp: {code: "wrong"}}
    assert_page "aikotoba/totps/show", variable: credential_class, **failure

    credential = @account.reload.totp_credential
    post aikotoba.create_two_factor_totp_path, params: {totp: {code: ROTP::TOTP.new(credential.secret).now}}
    follow_redirect!
    assert_page "aikotoba/totps/show", variable: "NilClass", messages: [I18n.t(".aikotoba.messages.totp.enabled")]

    delete aikotoba.destroy_two_factor_totp_path, params: {totp: {code: "wrong"}}
    assert_page "aikotoba/totps/show", variable: "NilClass", **failure
  end

  test "the README's example draws the admin sign in page, and leaves the others to Aikotoba's views" do
    Aikotoba.config.page_renderer = :render_aikotoba_page

    get "/admin/sign_in"
    assert_response :ok
    assert_select "head title", "Dummy"
    assert_select ".admin-sign-in"

    post "/admin/sign_in", params: {account: {email: @account.email, password: "wrong"}}
    assert_response :unprocessable_entity
    assert_select ".admin-sign-in p", I18n.t(".aikotoba.messages.authentication.failed")

    get aikotoba.new_session_path
    assert_response :ok
    assert_select ".aikotoba-sessions-new"

    post aikotoba.create_session_path, params: {account: {email: @account.email, password: "wrong"}}
    assert_response :unprocessable_entity
    assert_select ".aikotoba-sessions-new"
  end

  test "a format with no view gets the HTML page, with page_renderer or without" do
    [nil, :render_aikotoba_page].each do |page_renderer|
      Aikotoba.config.page_renderer = page_renderer

      get "#{aikotoba.new_session_path}.json"
      assert_response :ok
      assert_equal "text/html", response.media_type
    end
  end

  test "every page has its view" do
    views = Dir[Aikotoba::Engine.root.join("app/views/aikotoba/*/*.html.erb")]
      .map { |path| path.delete_prefix("#{Aikotoba::Engine.root}/app/views/").delete_suffix(".html.erb") }
      .reject { |view| view.start_with?("aikotoba/account_mailer/") || File.basename(view).start_with?("_") }

    assert_equal views.sort, PAGE_VARIABLES.keys.sort
  end
end
