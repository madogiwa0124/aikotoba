# CHANGELOG

## Unreleased

- Add `page_renderer`, the name of a method in your `parent_controller` that draws Aikotoba's pages, for when putting your own view at the same path isn't enough: another template or layout per scope, a component object, an element for JavaScript to mount on. It is called instead of `render`, with the same arguments. `nil` by default, which uses Aikotoba's views. See the README. Two things change without it too, since the pages are now rendered explicitly, by the path of their view:
  - a format with no view (`/sign_in.json`) gets the HTML page instead of a 406;
  - **Breaking**: if you route a subclass of one of Aikotoba's controllers yourself, `super` in an action that shows a page now renders it. Set what your view needs before calling `super`, and put the view at Aikotoba's path (`aikotoba/sessions/new`), not the subclass's.

- Fix a page of another engine mounted in the host app (e.g. a jobs dashboard at `/admin/jobs` whose controllers inherit your `ApplicationController`) being put in the default scope instead of the scope whose `root_path` covers it, so `aikotoba_current_account` read the default scope's session cookie and an admin signed in to the `admin` scope was sent to `/admin/sign_in`. Since the scope came to be resolved relative to the engine's mount point, it was read from such a controller's `path_info`, which is relative to that other engine's mount point (`/`). The scope is now resolved from the path the app sees.

- **Breaking**: Remove the experimental `MagicLinkAuthenticatable` (sign in with a one-time link sent by email), added in v0.3.0. Its settings (`magic_link_authenticatable`, `magic_link_token_expiry`, `magic_link_rate_limit_options`, the scopes' `magic_link_path`), its routes (`/magic_link`), `Aikotoba::MagicLinksController`, `Aikotoba::Account::MagicLink`, `Aikotoba::Account::MagicLinkToken`, `Aikotoba::AccountMailer#magic_link`, the `magic_link_authenticatable?` controller and view helper, the `new_magic_link_path` / `create_magic_link_path` / `authenticate_via_magic_link_path` route helpers and the `aikotoba.magic_links.*` / `aikotoba.messages.magic_link.*` / `aikotoba.mailers.magic_link.*` translations are gone. Remove `config.magic_link_authenticatable` and the other settings from your initializer, along with any `magic_link_path` you pass to `default_scope` or `add_scope`: Aikotoba no longer draws it but still checks every `*_path` of a scope at boot. If you copied Aikotoba's views, remove the magic link link from `sessions/_links.html.erb`. If you created the `aikotoba_account_magic_link_tokens` table, drop it with a migration of your own: `Aikotoba::Account` no longer deletes its rows, so destroying an account that still has one fails on the foreign key.

  ```ruby
  class DropAikotobaAccountMagicLinkTokens < ActiveRecord::Migration[8.1]
    def change
      drop_table :aikotoba_account_magic_link_tokens do |t|
        t.belongs_to :aikotoba_account, null: false, foreign_key: true, index: {unique: true, name: "index_account_magic_link_tokens_on_account_id"}
        t.string :token, null: false, index: {unique: true}
        t.datetime :expired_at, null: false
        t.timestamps
      end
    end
  end
  ```

- Add two-factor sign in, turned on per scope by listing the second factors it offers in `two_factor_strategies` (empty by default): `:totp`, a code from an authenticator app, for accounts that set it up, and `:email_otp`, a one-time code sent by email, for any account. An account uses the first strategy in the list it can use, so `[:totp, :email_otp]` asks accounts with TOTP for their app's code and the others for an emailed one. After a correct password the account is sent to the scope's `two_factor_path` (`/two_factor`) instead of signed in, and the login session starts only once the code is entered. Every account of the scope passes a second factor, so a list without `:email_otp` is refused at boot. An emailed code expires after `email_otp_code_expiry` (10 minutes) and can be tried `email_otp_max_failed_attempts` times (5); each wrong code, emailed or TOTP, is a failed sign in, which locks the account with Lockable. A signed in account sets TOTP up, or turns it off with a current code, on the scope's `two_factor_totp_path` (`/two_factor/totp`); `Aikotoba::Account::TwoFactor::Totp#force_disable!` turns it off for an account that lost its device. TOTP needs the `rotp` and `rqrcode` gems in your Gemfile, and its secrets should be encrypted with `encrypted_token` (a warning is logged at boot otherwise). Uncomment the `aikotoba_account_email_otp_codes` and `aikotoba_account_totp_credentials` tables in the migration for the strategies you list. Your own sign in controller calls the new `aikotoba_begin_sign_in` instead of `aikotoba_sign_in` (see the README); in such a scope `aikotoba_sign_in` raises `Aikotoba::Errors::TwoFactorRequired` unless it is passed `two_factor: :verified`, so a controller that would let accounts skip the second factor fails instead. Adds `two_factor_rate_limit_options` (off by default), `totp_challenge_expiry`, `totp_issuer` and the `aikotoba.email_otp_code_issued`, `aikotoba.email_otp_sign_in_failed`, `aikotoba.totp_sign_in_failed`, `aikotoba.totp_enabled` and `aikotoba.totp_disabled` events; `sign_in` is reported once the code is entered. The test helpers' `aikotoba_sign_in` and `aikotoba_sign_out` take `scope:`, and `aikotoba_sign_in` enters a valid code for the strategy the account was challenged with. An emailed code protects against a leaked password, not against a taken-over mailbox; see the README.

- **Breaking**: `failed_attempts` is now reset when a login session starts (`Aikotoba::Account::Session.start!`, which `aikotoba_sign_in` calls), not when a password matches. `Aikotoba::Account::PasswordHash.authenticate_by` no longer resets it on its own. Signing in through Aikotoba's pages or helpers behaves as before. Code that checks a password with `PasswordHash.authenticate_by` without signing in (to confirm a sensitive action, say) no longer clears earlier failures; call `account.authentication_success!` yourself if it should. The change keeps a correct password from resetting the count while a second factor is still to come, so someone who knows the password can't get a fresh set of code guesses by signing in again.

- Add `sign_in_rate_limit_options` and `registration_rate_limit_options`, off (`{}`) by default like the other rate limit settings, to rate limit `POST /sign_in` and `POST /sign_up`. Lockable locks one account after too many failures, which does nothing against credential stuffing spread across many accounts, and sign up answers "Email has already been taken" for any existing email, so without a limit it could check any number of emails. A limited request raises `ActionController::TooManyRequests` (a 429), like the other rate limits. Rails doesn't generate a `public/429.html`, so add one or a `rescue_from` (see the README) or users caught by a limit get an empty page in production. Key sign in by IP (`by: -> { request.remote_ip }`), not by email: a per-email limit lets anyone block an account's sign in. The README's Rate Limiting section explains the trade-off, why counters are shared between scopes, and why the cache store has to be shared between processes. A refused request reports no `aikotoba.*` event, not even `sign_in_failed`; subscribe to Rails' `rate_limit.action_controller` notification to see them.

- **Breaking**: A rate limit setting without `only:` or `except:` now limits the `create` action only. Before, it limited every action of the controller, so showing the form and following a confirmation, unlock or password reset link counted against the limit and could be refused. The README's examples always set `only: :create`, which still works. To limit other actions too, set `only:` yourself. Every rate limit setting also now counts a subclass of the controller that your app routes itself against the same limit as the engine's controller, instead of a separate one, unless the options set `scope:`.

- **Breaking**: Reject scope configurations that let one scope's requests or sessions reach another, with `Aikotoba::Errors::InvalidScopeConfiguration` when the scope is added or at boot:
  - an added scope without its own `session_key`. `add_scope` copies it from the default scope unless set, and two scopes sharing a session cookie read each other's: a scope without `authenticate_for` accepted the other's sessions, and one with it deleted the cookie of a session it didn't accept, signing the account out of the other scope. Set a `session_key` on every added scope; a blank one is rejected too. Renaming a scope's `session_key` signs its accounts out once;
  - a route served as another scope than the one that draws it. Requests go to the first added scope whose `root_path` covers them, so this rejects an added scope at the same `root_path` as another, or under one added before it (`"/admin/super"` added after `"/admin"`, whose pages all went to `"/admin"`), and a path of the default scope under an added scope's `root_path` (a default `sign_in_path` of `"/admin/login"` with an `"/admin"` scope).

- **Breaking**: Fix scopes when `Aikotoba::Engine` is mounted somewhere other than `"/"`. The scope of a request was found by matching the full request path against `root_path`, which is relative to the mount point like every route path, so with the engine mounted at `"/auth"` no request ever matched an added scope. Every engine page fell back to the default scope: `/auth/admin/sign_in` signed in accounts outside the `admin` scope's `authenticate_for`, under the default scope's session key. The request path is now matched with the mount point removed. Engines mounted at `"/"` are not affected. With another mount point, your app's own controllers that include `Aikotoba::Authenticatable` change too: a page is now in an added scope only when it is under the mount point plus that scope's `root_path` (`/auth/admin/...`), and a page outside the mount point (`/admin/...`) is in the default scope. The private `Aikotoba::Scopable#aikotoba_calc_scope_from` is removed: a request's scope is now resolved by `Aikotoba.scopes.name_for_path`, so an app that overrode `aikotoba_calc_scope_from` to choose the scope its own way must override `aikotoba_scope` instead.

- Log an `info` line, prefixed `[Aikotoba]`, when a confirmation, unlock or password reset email is not sent because no account matches the email. The user sees the same page either way, so before this nothing told an unsent email from a sent one. The line names the scope but not the email, which `filter_parameters` can't mask in a log message. Aikotoba's log lines now all go through `Aikotoba.logger`, which writes to `Rails.logger` with that prefix.

- Report the `email` of `aikotoba.sign_in_failed` normalized the way accounts are looked up (stripped and lowercased), instead of as submitted. A subscriber counting failures per address no longer sees `"Victim@x.com"`, `"victim@x.com "` and `"VICTIM@x.com"` as three addresses. `filter_parameters` masking still applies.

- **Breaking**: Remove the overridable `before_*_process` / `after_*_process` / `failed_*_process` hook methods from every controller (sessions, sign up, confirm, unlock and recovery). Overriding them with `class_eval` no longer has any effect. Instead:
  - to react to something that happened (logging, audit trails, alerts), subscribe to the `aikotoba.*` events (see the README's Events section). That covers the `after_*` hooks and `failed_sign_in_process` (`sign_in_failed`);
  - to stop a request before Aikotoba handles it (what most `before_*` hooks were for), add a `before_action` to your `ApplicationController`, which Aikotoba's controllers inherit, limited to them with `if: -> { is_a?(Aikotoba::ApplicationController) }` (see the README);
  - to change a flow or do more in the same transaction, such as creating a profile with the account (what `after_create_account_process` was usually overridden for), checking an account after its password matched, handling a validation error on sign up or password reset (`failed_create_account_process` / `failed_recover_process`), or doing something when a token is requested for an email with no account (`failed_send_*_token_process`), write your own controller on the model methods, as in the README's Registrable example.

- **Breaking**: Rename `Aikotoba::Account::Lock.create_unlock_token!` to `Aikotoba::Account::Lock.create_token!`, the name `Confirmation` and `Recovery` already use. The old name is removed, so replace any call to it with `create_token!`; the arguments are unchanged.

- Fix the confirm, unlock and password reset request endpoints answering an `ActiveRecord::RecordNotFound` raised while issuing the token or sending the email with the "email sent" message, as if nothing had gone wrong. Only a missing account gets that response now, as before, so an unknown email is still answered like a known one. Any other error is raised as usual, like in every other action, with no redirect already set, so a `rescue_from` in your app can render its own response. One way to hit this was an `aikotoba.*_token_issued` subscriber raising `RecordNotFound` where `Rails.event.raise_on_error` is on (by default, when `consider_all_requests_local` is).

- Fix `aikotoba_sign_out` leaving the session record behind when nothing had read the current account or session first in that request, as in an app's own sign out action that calls it straight away. The cookie was deleted, but the session stayed valid in the database until it expired. It now loads the session from the cookie itself, so it is always revoked.

- Report authentication events through `Rails.event`: `aikotoba.sign_in`, `aikotoba.sign_out`, `aikotoba.sign_in_failed`, `aikotoba.account_registered`, `aikotoba.account_confirmed`, `aikotoba.account_locked`, `aikotoba.account_unlocked`, `aikotoba.password_recovered`, and `aikotoba.confirmation_token_issued` / `unlock_token_issued` / `recovery_token_issued` (with `notified`, whether the email was sent). Payloads hold ids and names, not records. They are reported from the models and the sign in helpers, so custom controllers built on them report them too, and every event but `sign_in_failed` waits for the transaction to commit. See the README's Events section.

## :gift: 2026/11/09 `v0.3.0` released.

- **Breaking**: Remove the `origin` column from `aikotoba_account_sessions`. Nothing in Aikotoba reads or writes it, and the canonical migration no longer creates it. Existing installs should drop it with a migration of their own:

  ```ruby
  class RemoveOriginFromAikotobaAccountSessions < ActiveRecord::Migration[8.1]
    def change
      remove_column :aikotoba_account_sessions, :origin, :string, null: false, default: "browser"
    end
  end
  ```

- **Deprecated**: the `Aikotoba.xxx = ...` writers, `Aikotoba.add_scope` and `Aikotoba.default_scope=`. They still work, but log a deprecation warning and will be removed in 1.0. Set the same values in `Aikotoba.configure` instead (`config.xxx = ...`, `config.add_scope`, `config.default_scope =`). The warnings go through `Aikotoba.deprecator`, registered as `Rails.application.deprecators[:aikotoba]`, so its behavior follows your app's deprecation settings.

- Add `Aikotoba.configure`, which yields an `Aikotoba::Configuration` holding every setting, scopes included, and checks the scopes once the block has set everything. The README now configures Aikotoba this way: `config.confirmable = true`, `config.add_scope(:admin, {...})`, `config.default_scope = {...}`. Settings are still read with `Aikotoba.xxx`. The existing `Aikotoba.xxx = ...`, `Aikotoba.add_scope` and `Aikotoba.default_scope=` writers keep working.

- Draw each route path of a non-default scope under that scope's `root_path`. A path already under it (`/admin/sign_in`) is unchanged, and any other path is prefixed with `root_path`. Before, a path that `add_scope` copied from the default scope (e.g. `magic_link_path` left as `/magic_link` in an `/admin` scope), or one set outside `root_path`, was drawn as is and served as the default scope. A magic link sent from the admin pages, for instance, signed the account in to the default scope's session. Configurations that already keep their paths under `root_path`, like the README's examples, draw the same routes as before. A trailing slash on `root_path` (`"/admin/"`) is now ignored when matching request paths. Before, such a scope matched no request, so all of its pages were served as the default scope. An absolute path set on the added scope itself outside its `root_path` is prefixed too, with a warning logged at boot. An added scope whose `root_path` is not an absolute path other than `"/"` now raises `Aikotoba::Errors::InvalidScopeConfiguration`. That includes `"/"` copied from the default scope when `root_path` is unset. Before, a `"/"` scope matched only `/` itself, and a malformed one such as `"admin"` matched nothing, so every other page was served as the default scope; with the matching above, a `"/"` scope would have taken over every request instead.

- **Breaking**: Two scopes can no longer share an `authenticate_for` value. `add_scope`, and app boot (after your initializers), raise `Aikotoba::Errors::InvalidScopeConfiguration` instead. The scope an account's emails link to is picked by its target type, so a shared value made that choice ambiguous. Note that `add_scope` copies `authenticate_for` from the default scope unless you pass it. If your default scope sets one, pass `authenticate_for:` (or `nil`) to each added scope.

- **Breaking**: A scope's confirm, unlock, password reset and magic link endpoints now only handle accounts that can sign in to that scope. With `authenticate_for` set, they send emails only to accounts with that `authenticate_target_type` and return 404 for tokens belonging to other accounts. Before, for example, `/admin/recover` would send a reset email to any account. The emails now link to the account's own scope (the first scope whose `authenticate_for` matches, else the default scope) instead of always to the default scope. Links in emails sent before upgrading still point to the default scope's paths. Those keep working when the default scope has no `authenticate_for`, and otherwise the user can request a new email.

- **Breaking**: A scope with `authenticate_for` no longer gets a sign up route (`sign_up_path`) or a sign up link on its sign in page, even when `Aikotoba.registerable` is enabled. Before, `Aikotoba.registerable` was global, so every scope exposed a public sign up form. The README's `after_create_account_process` example then created an `Admin` for any sign up under `aikotoba_scope.admin?`, which let anyone create an Admin account. Without that hook, the form created accounts with no target that could never sign in to that scope. Create those accounts yourself instead (see the README), and remove any `aikotoba_scope.admin?`-style branch that builds a restricted target from your `after_create_account_process`.

- **Breaking**: Require Rails 8.1 or later (was `>= 6.1.4`). Rails 7.2 has reached end of life and 8.0 is about to, so only 8.1 is tested and supported. Token emails now wait for `ActiveRecord.after_all_transactions_commit` (added in Rails 7.2), and rate limiting no longer has a Rails version check.

- **Breaking**: Confirmation, unlock, password recovery and magic link emails are now sent with `deliver_later` instead of `deliver_now`, and only after every open transaction commits. Previously they were sent inside the transaction that created the token, so a rollback (e.g. an exception in `after_create_account_process`) could leave the user holding a link to a token that no longer exists, and an SMTP outage turned the request into a 500. Configure a persistent Active Job backend in production; the default `:async` adapter loses queued emails on restart. In tests, wrap the step that sends the email in `assert_emails` (or `perform_enqueued_jobs`) before reading `ActionMailer::Base.deliveries`.

- **Breaking**: Remove `Aikotoba.keep_legacy_login_session` and the migration path that turned a pre-v0.2.0 `session[session_key]` (account id) into a cookie + DB session. It was a v0.2.0 upgrade aid. Delete any `Aikotoba.keep_legacy_login_session = ...` line from your initializer, since it now raises `NoMethodError`. Apps upgrading straight from v0.1.x will see sessions created by v0.1.x signed out once.

- **Breaking**: Remove the deprecated top-level scope accessors (`Aikotoba.sign_in_path`, `Aikotoba.sign_in_path=`, and the same pair for every other `default_scope` key) along with `Aikotoba::DEPRECATOR`. They have warned since v0.2.0. Replace `Aikotoba.sign_in_path = "/login"` with `config.default_scope[:sign_in_path] = "/login"` (or `config.default_scope = {sign_in_path: "/login"}`) in `Aikotoba.configure`, and `Aikotoba.sign_in_path` with `Aikotoba.default_scope[:sign_in_path]`. Leftover calls now raise `NoMethodError`.

- Move password storage off `Aikotoba::Account` entirely into a new `Aikotoba::Account::PasswordHash` model/table (`aikotoba_account_password_hashes`, association `account.password_hash`), so `Account` no longer depends on password-based authentication. `Account#password`/`#password=`/`#password_digest`/`#authenticate`/`#authenticate_by`/`#recover!` no longer exist; `account.password_hash` exposes no plaintext reader either — only `account.password_hash&.digest` (the stored hash) is public, and there is no `#value`/`#plaintext` getter, only `#generate(input)` to (re)compute it.

  **Breaking schema change** — this gem edits its canonical migration in place rather than shipping incremental migrations, so re-running `bin/rails aikotoba:install:migrations` will *not* pick up this change for existing installs. Add a migration by hand:

  ```ruby
  class MigratePasswordDigestToAikotobaAccountPasswordHashes < ActiveRecord::Migration[7.0]
    def up
      create_table :aikotoba_account_password_hashes do |t|
        t.belongs_to :aikotoba_account, null: false, foreign_key: true, index: {unique: true, name: "index_account_password_hashes_on_account_id"}
        t.string :digest, null: false
        t.timestamps
      end

      execute <<~SQL
        INSERT INTO aikotoba_account_password_hashes (aikotoba_account_id, digest, created_at, updated_at)
        SELECT id, password_digest, created_at, updated_at FROM aikotoba_accounts
      SQL

      remove_column :aikotoba_accounts, :password_digest
    end

    def down
      add_column :aikotoba_accounts, :password_digest, :string
      execute <<~SQL
        UPDATE aikotoba_accounts
        SET password_digest = aikotoba_account_password_hashes.digest
        FROM aikotoba_account_password_hashes
        WHERE aikotoba_account_password_hashes.aikotoba_account_id = aikotoba_accounts.id
      SQL
      change_column_null :aikotoba_accounts, :password_digest, false
      drop_table :aikotoba_account_password_hashes
    end
  end
  ```

  (The `down` step's `UPDATE ... FROM` syntax is PostgreSQL; adjust for MySQL/SQLite if needed.)

  The `down` step's `change_column_null` will fail if any account was created without a
  password (e.g. via `Account.build_by(attributes: {email:})`, which this release
  intentionally allows at the model layer). If you may have such accounts, back them out
  or give them a password before rolling back.

- `Account.build_by(attributes:)`/`.create_by!(attributes:)` (create) and the new `#update_by(attributes:)`/`#update_by!(attributes:)` (update) all accept a flat `:password` key and translate it into the `password_hash` association, so the `account[password]` form/params contract is unchanged and neither creating nor updating an account's password requires knowing `password_hash`/`#generate` directly. `account.update!(password: ...)`/`Account.create!(email:, password:, ...)` don't work — `Account` has no `password=` for mass-assignment to land on.
- `Account::PasswordHash.authenticate_by` is constant-time with respect to account/password state for any non-blank password: an account that doesn't exist and an account that exists but has no password both cost the same as a real failed-password attempt, so neither is distinguishable from the other by response time. A blank password is handled separately and returns instantly without hashing — safe, since the caller already knows their own input was blank, so its speed reveals nothing about the account.
- `Aikotoba::Test::AuthenticationHelper#aikotoba_sign_in` (both `Request` and `System` variants) now requires an explicit `password:` keyword argument instead of reading it off the account — `aikotoba_sign_in(account, password: "the-plaintext-password")`.
- Add (experimental) `MagicLinkAuthenticatable`: sign in via a one-time link sent by email, no password required. Set `config.magic_link_authenticatable = true` in `Aikotoba.configure` to enable. Works for accounts with no password at all, since password storage is entirely owned by `Aikotoba::Account::PasswordHash`.
- Optional features' tables now ship **commented out** in the canonical migration instead of being created unconditionally. All four (Confirmable, Lockable, Recoverable, MagicLinkAuthenticatable) default to off, so a fresh `bin/rails aikotoba:install:migrations` + `db:migrate` creates only the always-required tables (accounts / password hashes / sessions); uncomment the block for each feature you actually enable. Enabling a feature after that migration has run means adding the same `create_table` in a migration of your own. See the README's [Getting Start](README.md#getting-start) section. (Existing installs are unaffected: this is still a single, edited-in-place migration, so nothing new is copied and nothing is dropped from a database that already has these tables.)

- `Account#destroy!`/`Account::Session#destroy!` (and `#revoke!`) no longer unconditionally query each optional feature's token table. Each optional `has_one` (`confirmation_token`, `unlock_token`, `recovery_token`, `magic_link_token`) is now cleaned up via a `before_destroy` callback instead of an unconditional `dependent: :destroy`, which skips a token table that doesn't exist (a schema-cache lookup, so no per-destroy query cost). Combined with the migration split above, this makes it safe for an unused feature's table to not exist at all, while still cleaning up leftover token rows if you enable a feature, use it, and later turn its flag back off. (Turning a flag on without migrating its table remains unsupported and will still raise a real database error the first time that feature's code path runs — see the README.)
- Add opt-in redirect back to the originally requested page after sign in: replace the `redirect_to` in your `authenticate_account!` with `aikotoba_request_authentication` (provided by `Aikotoba::Authenticatable`, modeled on the Rails authentication generator's `request_authentication`), and a successful sign in (password or [MagicLinkAuthenticatable](README.md#experimental-magiclinkauthenticatable)) redirects back to that `request.fullpath` instead of `after_sign_in_path`. Only a non-XHR HTML `GET` with a non-protocol-relative path is stored, per scope, and it's consumed at most once. See the README's [Authenticatable](README.md#authenticatable) section.

## :gift: 2026/02/25 `v0.2.0` released.

- Add multi-scope support
  - https://github.com/madogiwa0124/aikotoba/commit/c9f953f
- Migrate session management to signed cookies + DB-backed sessions
  - https://github.com/madogiwa0124/aikotoba/commit/21d0df4
- Add rate limiting for email-sending endpoints (Rails 8+ only)
  - https://github.com/madogiwa0124/aikotoba/commit/460ad29
- Set the autocomplete attribute to improve accessibility.
  - https://github.com/madogiwa0124/aikotoba/commit/0ae56da81f86070f9875c747cdd76314274b3f7e

## :gift: 2022/05/29 `v0.1.1` released.

- Dependent classes and values can be injected with initialize.
  - https://github.com/madogiwa0124/aikotoba/commit/630f031a5b20262f758273c38a4a28702eb6b344
- The flg for prevent timing attack can be passed as an argument.
  - https://github.com/madogiwa0124/aikotoba/commit/50da94229d825604fa06fab9d9d747966bc63258
- Removed namespace `Value`.
  - https://github.com/madogiwa0124/aikotoba/commit/1be0f3942d9dcb8267f18f36f2020c42c1ed7d48

## :gift: 2022/03/11 `v0.1.0` released.

- :tada: first release
