# Copilot Instructions for Aikotoba

This repository is a Rails Engine gem that provides simple email/password authentication. Use these notes to be productive quickly when navigating, extending, and testing the engine.

## Big Picture

- Engine: Isolated via `Aikotoba::Engine` in [lib/aikotoba/engine.rb](../lib/aikotoba/engine.rb). All routes/controllers/models live under the `Aikotoba` namespace.
- Core flows: Sign in/out live in [app/controllers/aikotoba/sessions_controller.rb](../app/controllers/aikotoba/sessions_controller.rb); registration, confirmation, lock/unlock, and recovery are implemented as separate controllers and models under `app/controllers/aikotoba/*` and `app/models/aikotoba/account/*`.
- Session model: Login sessions are persisted in [app/models/aikotoba/account/session.rb](../app/models/aikotoba/account/session.rb) and paired with a signed cookie managed by the controller concern [app/controllers/concerns/aikotoba/authenticatable.rb](../app/controllers/concerns/aikotoba/authenticatable.rb).
- Configuration and scopes: Every setting, scopes included, lives on one `Aikotoba::Configuration` ([lib/aikotoba/configuration.rb](../lib/aikotoba/configuration.rb), `SETTINGS` lists them, `initialize` holds the defaults). Host apps set them in `Aikotoba.configure { |config| ... }` ([lib/aikotoba.rb](../lib/aikotoba.rb)), which validates the scopes once the block is done; everything reads them through `Aikotoba.xxx`, delegated to `Aikotoba.config`. The `Aikotoba.xxx=` / `add_scope` / `default_scope=` writers are kept for initializers written before `configure`, but are deprecated (`Aikotoba.deprecator`, registered in `Rails.application.deprecators` by the engine) and go away in 1.0, so don't add new ones and don't document them. The engine's own code and tests write through `Aikotoba.config.xxx =` (or `configure`); `test_helper.rb` sets the deprecator to `:raise`, so a leftover old writer fails the suite, and only `ConfigurationTest` calls them, inside `assert_deprecated`. Add a new setting to `SETTINGS` and `initialize`, not as a module accessor. `test_helper.rb` swaps in a copy of the booted configuration around every test (`Configuration#initialize_copy` deep-copies each value), so a test may change settings without restoring them. The exception is a teardown that reloads a class reading a setting at load time (`TokenEncryptableTest`, `EmailOtpCodeEncryptionTest`, `TotpCredentialEncryptionTest`, `RateLimitTest`, `SignInRateLimitTest`): it runs before that swap, so it resets the setting itself first. Scopes control paths and behavior (e.g., `sign_in_path`, `session_key`, `authenticate_for`).

## Routing and Scopes

- Routes are generated per scope in [config/routes.rb](../config/routes.rb), enabling or disabling feature groups via constraints in [lib/aikotoba/constraints](../lib/aikotoba/constraints).
- Scopes are merged from `default` and can be extended via `config.add_scope(:admin, {...})` inside `Aikotoba.configure`. A request belongs to the first added scope whose `root_path` covers its path relative to the engine's mount point, else to the default scope (`Scopes#name_for_path`). See examples in the README.
- Helper: Controllers include `Aikotoba::Scopable` to fetch the current scope config and expose `aikotoba_scoped_path`.

## Authentication Pattern

- Include concern: Apps include `Aikotoba::Authenticatable` (often in `ApplicationController`) to get `aikotoba_current_account`, `aikotoba_sign_in`, and `aikotoba_sign_out`. See [app/controllers/concerns/aikotoba/authenticatable.rb](../app/controllers/concerns/aikotoba/authenticatable.rb).
- DB + Cookie session: On sign-in, a new `Aikotoba::Account::Session` record is created and a signed cookie with the token is set. On sign-out, the record is revoked and the cookie cleared.
- Target type filtering: If a scope sets `authenticate_for`, authentication and session lookup filter by `authenticate_target_type`.

## Models and Features

- Account: Generic identity and session/lock bookkeeping in [app/models/aikotoba/account.rb](../app/models/aikotoba/account.rb) — `authenticate_target` ("authenticate_for"), sessions, the `authenticatable` scope, `failed_attempts`/`locked` counters. It does not know how credentials are checked.
- Tokens: Confirmation/Unlock/Recovery tokens under [app/models/aikotoba/account/\*](../app/models/aikotoba/account) use `Account::Token` ([app/models/aikotoba/account/token.rb](../app/models/aikotoba/account/token.rb)).
- Token encryption: Optional deterministic encryption for `token` fields via `Aikotoba.encrypted_token`. See concern in [app/models/concerns/aikotoba/token_encryptable.rb](../app/models/concerns/aikotoba/token_encryptable.rb) and note AR 7+ requirement.

### Auth method ownership principle

`Account` must not depend on the concrete implementation of any authentication
method. Each method owns a class that holds its own credential storage,
matching logic, and authentication entry point — `Account` only holds what's
generic across methods (identity, sessions, `authenticate_target`,
brute-force lock counters). Password is the first (and currently only)
example of this:

- Storage + matching: [app/models/aikotoba/account/password_hash.rb](../app/models/aikotoba/account/password_hash.rb) — `Aikotoba::Account::PasswordHash` (table `aikotoba_account_password_hashes`) owns the password digest and `#match?`. `Account` itself has no password-shaped methods at all, only a `has_one :password_hash` association (`account.password_hash&.digest`). There is no public plaintext reader — `#generate(input)` computes and stores the digest, but the plaintext it was given is kept in a private `plaintext` reader, only used internally by the presence/length validation. `Registrable#build_by`/`.create_by!` (create-side) and `#update_by`/`#update_by!` (update-side counterpart, since `account.update!(password:)` can't work any more than `Account.new(password:)` can) are the only places that still know the `:password` key exists, translating it into `(build_)password_hash.generate(password)` so the flat `account[password]` form/params contract stays unchanged. Association/attribute naming deliberately avoids the bare word `password` — Rails' `has_secure_password` convention makes `.password` almost universally mean "returns a plaintext string", and a `has_one :password` here previously caused a real bug (a test helper read `account.password.value`, silently broken for any reloaded account, since that plaintext is never persisted).
- Auth entry point: `Aikotoba::Account::PasswordHash.authenticate_by(attributes:, target_type_name:)` — not `Account.authenticate_by`. It finds the candidate account via the generic `Account.find_by_identifier`, then owns the credential check and the failed/success bookkeeping, triggering `Account::Lock` when appropriate. It also pays a constant Argon2 cost even when the found account has no `password_hash`, so "account exists but has no password" isn't distinguishable from "wrong password"/"account not found" by response time.
- Recovery: `Account::PasswordHash#recover!` (not `Account#recover!`) owns resetting the credential. `Account::Recovery` ([app/models/aikotoba/account/recovery.rb](../app/models/aikotoba/account/recovery.rb)) still owns the generic token lifecycle (issue/notify/destroy). `register!`'s `save!` failing on a nested `password_hash` validation needs **no error-remapping code at all** — Rails wraps has_one/belongs_to autosave validation failures in `ActiveModel::NestedError`, whose `#message` delegates straight to the *original* error's own base (`password_hash`, which does respond to its own attributes), so `account.errors.full_messages` never raises even though `Account` has no real `password_hash.plaintext`-shaped method. Only the *display label* needed help, via `config/locales/en.yml`'s nested `activerecord.attributes.aikotoba/account/password_hash.plaintext`. The one place a real remap is still required is `Account::Recovery#recover!`'s "account has no password_hash" guard clause, which calls `errors.add(:password_hash, :blank)` directly — `.add` (unlike `.import`/autosave) builds a plain, non-delegating `Error` against `Account` itself, so it genuinely needs a real attribute Account responds to (the `has_one` reader, not the removed `:password`).

When adding a new auth method, mirror this shape (own class, own
`authenticate_by`, own storage/recovery) rather than adding another
method-specific branch to `Account`. Generic mechanisms that any
credential-guessing method could reuse (e.g. the `Lockable` lock/unlock
counters and scopes) stay on `Account`; only the *decision* to trigger them
lives in the method's own `authenticate_by`.

`Account.build_by`/`register!` intentionally do not require any credential
to be present — `build_by` only builds a `password` association when a
`:password` key is actually passed in, and `register!` happily saves an
account with no credential at all. This is by design, not a gap: a future
passwordless method (magic link, passkey) would need to be able to register an
account through the exact same generic entry point without a password ever
existing. Enforcing "this account must have a usable credential" is the
job of the specific registration flow, not the generic model layer — e.g.
`AccountsController#build_account` (the password sign-up form) defaults
`:password` to `""` before calling `build_by` specifically so
`Account::PasswordHash`'s own presence validation rejects an omitted password.
A different auth method's registration controller would enforce its own
credential's presence the same way, on its own terms.

### Optional-feature schema: per-feature migrations and destroy-safety

Confirmable/Lockable/Recoverable own one table each, and each two-factor strategy one
(`aikotoba_account_confirmation_tokens` / `_unlock_tokens` / `_recovery_tokens` /
`_email_otp_codes` / `_totp_credentials`). Two related but separate conventions apply to them:

**Migration layout**: everything stays in the single canonical
[db/migrate/20211204121532_create_aikotoba_accounts.rb](../db/migrate/20211204121532_create_aikotoba_accounts.rb),
edited in place per the [Developer Workflows](#developer-workflows) section
below. The always-required tables (`aikotoba_accounts`,
`aikotoba_account_password_hashes`, `aikotoba_account_sessions`) are live;
each optional feature's `create_table` sits **commented out** below them,
since every one of those features defaults to off. A host app uncomments the
blocks it wants before `db:migrate`, or adds an equivalent migration of its
own if it enables a feature later. When adding a new optional feature, add
its table to that file commented out too — don't create a separate migration
file, and don't leave it enabled by default.

The dummy app can't uncomment a file it doesn't own, and its tests exercise
every feature, so it creates the optional tables in its own
[test/dummy/db/migrate/20260821000001_create_aikotoba_optional_tables.rb](../test/dummy/db/migrate/20260821000001_create_aikotoba_optional_tables.rb)
(`test_helper.rb` puts both `test/dummy/db/migrate` and the engine's
`db/migrate` on `ActiveRecord::Migrator.migrations_paths`). Keep it in sync
when you change a commented-out block, or `test/dummy/db/schema.rb` will stop
matching what the engine ships.

**Destroy-safety**: `Account`'s optional `has_one` associations
(`confirmation_token`, `unlock_token`, `recovery_token`, `email_otp_code`, `totp_credential`)
are declared **without**
`dependent: :destroy`. Each instead has a guarded `before_destroy`. This is
deliberate, not an oversight — `dependent: :destroy` registers an
*unconditional* Rails callback that queries the association's table on every
parent destroy, which is exactly what raised `PG::UndefinedTable` for host
apps that had a feature's flag off and therefore never migrated its table
(e.g. `Web::Admin::AccountsController#destroy` failing on the since-removed
magic link feature's `aikotoba_account_magic_link_tokens`). Ruby's `if` short-circuits the
right-hand side, so when the guard is false the association reader
(`confirmation_token`) is never called and the table is never queried.

The guard is **not** the feature flag. Gating on `confirmable?` and friends
covers the "never enabled, never migrated" case but breaks the opposite one:
a host app that used a feature and later switched its flag off still has rows
in that table, and skipping the cleanup strands them, so `Account#destroy!`
raises `ActiveRecord::InvalidForeignKey` (`PG::ForeignKeyViolation`) on the
orphaned child — something `dependent: :destroy` handled fine. The guards
therefore key off whether the table exists: `Account` declares each one with
`optional_has_one :confirmation_token, foreign_key: "aikotoba_account_id",
dependent: :destroy`, the macro from
[app/models/concerns/aikotoba/optional_association.rb](../app/models/concerns/aikotoba/optional_association.rb).
It resolves the table name off the association's reflection (no hardcoded
strings) and gates on a `schema_cache.data_source_exists?` lookup: table
missing ⇒ nothing was ever written, skip without querying; table present ⇒
clean up, flag or no flag. Being schema-cached (negative results included) it
costs at most one query per process — and, like anything schema-cached, a
process that was already running when the migration was applied needs a
restart to see the new table.

`test/models/aikotoba/account_test.rb`'s `DestroyingOptionalTokens` class
guards all three properties (cleanup happens, cleanup survives a flag being
turned off, missing tables are never queried); the last one drops the tables
inside a rolled-back transaction, which works because SQLite has
transactional DDL.

A scope-based alternative (`has_one :confirmation_token, -> { confirmable? ? all : none }, ...`)
was tried and does **not** work, even though it looks like it should:
Rails builds the association's implicit foreign-key `WHERE aikotoba_account_id = ?`
clause *before* applying any custom scope (`AssociationScope#apply_scope` →
`PredicateBuilder#build` → `type_for_attribute` → `load_schema!`), so it
still needs the target table's `columns_hash` — and therefore the table
itself — even when the scope would ultimately resolve to `.none`. Only a
guard at the Ruby call-site (never invoking the association reader at all)
avoids touching the table. Don't re-attempt the scope version.

`dependent: :destroy` does **two** jobs, and dropping it costs both. The one
we want to lose is the callback. The one we need to keep is
`HasOneAssociation#remove_target!`, which reads `:dependent` out of the
reflection's options to clear the previous record when a new one replaces it
(triggered by `build_x_token` + `.save!`, not just by the association
writer). Without it, `replace` falls back to nullifying the old row's foreign
key and re-saving it, which fails the column's `NOT NULL` constraint and
raises `ActiveRecord::RecordNotSaved`.

So the caller writes `dependent: :destroy` as they would on any `has_one`, and
`optional_has_one` splits it: withheld from `has_one` so no callback is
registered, then set on the reflection afterwards so the runtime half still
works.

```ruby
dependent = options.delete(:dependent)
has_one(name, **options)
reflect_on_association(name).options[:dependent] = dependent
```

Order matters; passing it to `has_one` registers the callback we are avoiding.
Keeping `dependent:` at the call site rather than implying it is deliberate —
the declaration should say what happens on destroy, exactly like a plain
`has_one`. Only `:destroy` (or omitting it) is supported; anything else raises
`ArgumentError`, because honouring `:nullify` and friends would mean forwarding
them to `has_one` and getting the unconditional callback back, and silently
ignoring them would be worse.

The upshot is that `build_x_token` + `save!` behaves like a normal `has_one`
again, so each owning class's `create_token!` (`Confirmation`, `Lock`,
`Recovery`) stays plain Rails and there is no special
`rebuild_`/`recreate_` verb to remember. Verified on Rails 8.1 (the
minimum supported version); `Aikotoba::AccountTest::OptionalHasOne` plus the three
"regenerated token" controller tests are what catch it if a future Rails stops
honouring a post-declaration option.

Note that `create_x_token!` (Rails' own generated method) does **not** work
here, and never did — `SingularAssociation#_create_record` saves the new
record *before* `set_new_record` replaces the old one, so it hits the unique
index on the account FK. Use `build_x_token` + `save!`.

Turning a flag **on** without migrating its table is still unsupported: that
direction raises a real database error the first time the feature's code path
runs, by design (see the migration-layout paragraph above and the README's
Getting Start section). `Account#destroy!` is the one operation that stays
safe either way.

### Events

Authentication events are `aikotoba.<event>` structured events reported through `Rails.event`. Each is a constant in [lib/aikotoba/event.rb](../lib/aikotoba/event.rb), made with `Event.define(name:, payload:, after_commit:)`, and reported as `Event::SignInFailed.report(email: ..., account_id: ..., target_type_name: ...)`; add a new event there, never as a bare `Rails.event.notify`. Each is a `Data` class, so a missing or unknown payload key raises `ArgumentError`, and `report` sends `Rails.event` the name and a Hash, never the event object, since `filter_parameters` only masks a Hash payload. The README's Events section lists them and their payloads. Report them from the model method that makes the change (`register!`, `Lock#lock!`, ...) or from the sign in helpers (`aikotoba_sign_in` / `aikotoba_sign_out`), never from an engine controller, so an app's own controller built on those methods reports the same events. `sign_in` / `sign_out` come from the helpers rather than `Session.start!` / `#revoke!` because the payload carries the scope, which only the request knows. Payloads hold plain values (`account_id`, not the account), since subscribers serialize them; `Session#event_payload` is the shared shape for sign in / sign out. `after_commit: true` (the default) is for something that happened: the event waits for every open transaction and is dropped on rollback, like the token emails. `after_commit: false` is only for a failed sign in (`SignInFailed`, `EmailOtpSignInFailed`, `TotpSignInFailed`), which has nothing to commit; `test/events_test.rb` checks that those stay the only ones, and that each constant's name matches its event name. Request details belong in `Rails.event`'s context, set by the host app, not in payloads. The README's subscriber example runs as is in `test/dummy` (`config/initializers/aikotoba_events.rb` enqueuing `AuthEventJob`), and `test/events_subscriber_test.rb` checks that every `aikotoba.*` event, and only those, gets through it with arguments Active Job can serialize; keep the two in step, and keep payloads to values Active Job serializes. Tests use `assert_event_reported` / `assert_no_event_reported`, always with an event name, since Rails itself reports `action_controller.*` events.

### Logging

The engine writes its own log lines through `Aikotoba.logger` (`Aikotoba.logger.warn("...")`, [lib/aikotoba/prefixed_logger.rb](../lib/aikotoba/prefixed_logger.rb)), which writes to the app's `Rails.logger`, looked up on every call, with each message prefixed `[Aikotoba]`; don't call `Rails.logger` directly or write the prefix by hand. It is a prefix rather than `ActiveSupport::TaggedLogging#tagged`, because `tagged` breaks through a `BroadcastLogger` with more than one logger (it returns an Array, or runs its block once per logger) and is missing on a logger an app set up without tagging; `test/prefixed_logger_test.rb` covers that case. Never log an email, a token or any other credential: `filter_parameters` masks request params and `Rails.event` payloads, not log messages. A log line is for operators finding out what happened (why a token email wasn't sent); something a subscriber should act on is an event instead (see [Events](#events)).

## Controller Conventions

- Base controller: All engine controllers inherit from [app/controllers/aikotoba/application_controller.rb](../app/controllers/aikotoba/application_controller.rb) which includes `EnabledFeatureCheckable` and `Scopable` and defines `aikotoba_controller?`.
- No overridable hooks: the engine's controllers have no `before_/after_/failed_*_process` methods any more. Don't add new override points to them. An app that needs to react to something subscribes to the events (see [Events](#events)); one that needs to stop a request first adds a `before_action` to its own `ApplicationController`, which the engine's controllers inherit (`test/dummy`'s `reject_blocked_ip`, covered by `test/controllers/before_aikotoba_action_test.rb`; keep the README's example in step with it); one that needs to change a flow or extend its transaction writes its own controller on the same model methods and sign in helpers, which is why events are reported from those and not from controllers. `test/dummy`'s `SignUpsController` and `SignOutsController` are such controllers, covered by `test/controllers/custom_sign_up_test.rb` and `test/events_test.rb`; keep the README's Registrable example in step with `SignUpsController`.
- Pages: every action that shows a page calls `aikotoba_render("aikotoba/<controller>/<view>")`, with any options `render` takes ([application_controller.rb](../app/controllers/aikotoba/application_controller.rb)), never `render` or only an implicit render, so that an app can draw it its own way through the `page_renderer` setting. This isn't an override point in the sense above: it decides how a page is drawn, not what the flow does. A page's path and the instance variables its view reads are public (the README's table); keep that table and `test/controllers/page_renderer_test.rb` in step when you add a page or change them.
- Rate limiting: each controller anyone can call without an account (sessions, accounts, confirms, unlocks, recoveries, two factors) includes `Protection::RateLimiting` ([app/controllers/concerns/aikotoba/protection/rate_limiting.rb](../app/controllers/concerns/aikotoba/protection/rate_limiting.rb)) and calls `aikotoba_rate_limit(<its>_rate_limit_options)` at class load. Every setting is `{}` (off) by default; keep new ones off too. `aikotoba_rate_limit` defaults `only:` to `:create` when neither `only:` nor `except:` is set, so a form, sign out or a token link is never limited, fixes `scope:` to the engine controller's `controller_path` (Rails reads it per request, so a host app's subclass would otherwise get a counter of its own), and leaves `with:` to Rails, so every endpoint raises `TooManyRequests` and the host app answers them in one place (`rescue_from` or `public/429.html`, see the README). Don't add per-controller responses: who sees them is mostly users caught by the limit, not attackers, and that response is the host app's to design. Counters are deliberately shared between Aikotoba scopes (Rails' default `scope:` is `controller_path`): the default scope signs in every account, so a per-scope counter would only add attempts against the same accounts. The README recommends keying sign in and sign up by IP and the token emails by email; don't change the sign in example to key by email, which lets anyone block a victim's sign in like Lockable does. A refused request reports no `aikotoba.*` event (the README points subscribers at `rate_limit.action_controller`). Tests for a setting reload its controller (`SignInRateLimitTest`, `RateLimitTest`).
- App-side example: The README shows aliasing `aikotoba_current_account` and implementing `authenticate_account!` in the host app controller.

## i18n

- Locale files: Default translations under [config/locales/en.yml](../config/locales/en.yml).
- UI texts, flash messages, and email contents are i18n-enabled so users can customize them according to their preferred language. Add or override translation files as needed.

## Developer Workflows

- Dependencies: Ruby on Rails `>= 8.1`; Argon2; optional Active Record Encryption. Gem dependencies are declared in [aikotoba.gemspec](../aikotoba.gemspec) and dev/test gems in [Gemfile](../Gemfile).
- Lunch dummy app: Use the engine-mounted dummy app under [test/dummy](../test/dummy). To start the server:

  ```sh
  bundle install
  bin/rails s
  ```

- Run linter: User [Standard Ruby](https://github.com/standardrb/standard) with default config. To run:

  ```sh
  bundle install
  bundle exec standardrb --fix
  ```

- Run tests: Uses Minitest. Default task runs all tests from [Rakefile](../Rakefile).

  ```sh
  bundle install
  bin/rails test    # or: bundle exec rake test
  ```

- Test setup: Loads the engine-mounted dummy app ([test/dummy](../test/dummy)) and SimpleCov in [test/test_helper.rb](../test/test_helper.rb). System tests default to `rack_test`. Engine-specific auth helpers live in [lib/aikotoba/test/authentication_helper.rb](../lib/aikotoba/test/authentication_helper.rb) and are required from `test_helper`.
- Manual checks: Mount the engine in a host app or use the dummy app under `test/dummy`. Run `bin/rails` inside the dummy to verify routes and flows.
- The standard Rails Minitest framework is used; this is not RSpec.

## Where to Look First (Examples)

- Engine isolation: [lib/aikotoba/engine.rb](../lib/aikotoba/engine.rb)
- Scope-aware routes: [config/routes.rb](../config/routes.rb)
- Session lifecycle: [app/controllers/concerns/aikotoba/authenticatable.rb](../app/controllers/concerns/aikotoba/authenticatable.rb), [app/models/aikotoba/account/session.rb](../app/models/aikotoba/account/session.rb)
- Config and scopes: [lib/aikotoba.rb](../lib/aikotoba.rb)
- Sign-in UX: [app/controllers/aikotoba/sessions_controller.rb](../app/controllers/aikotoba/sessions_controller.rb), views under [app/views/aikotoba/sessions](../app/views/aikotoba/sessions)
- Tests Code:
  - Unit tests: [test/models/aikotoba/account/session_test.rb](../test/models/aikotoba/account/session_test.rb)
  - Controller tests: [test/controllers/aikotoba/authenticatable_test.rb](../test/controllers/aikotoba/authenticatable_test.rb)
  - System tests: [test/system/aikotoba/sessions_test.rb](../test/systems/navigation_test.rb)

## Notes

- Two-factor sign in (`TwoFactorAuthenticatable`) is per scope, unlike the other feature flags: `two_factor_strategies` lists the strategies a scope offers, in order of preference (`Scope#two_factor_authenticatable?` is "the list isn't empty"), and every account of such a scope passes one (per-account opt-in doesn't exist yet; add a setting for it when it does, not before). Its routes are always drawn and gated by `TwoFactorAuthenticatableConstraint`, which reads the scope on every request (with `strategy:`, also whether the scope lists it: the TOTP set up routes). `Account::TwoFactor.validate_configuration!` (engine `after_initialize`, since it needs the models, unlike `Scopes#validate!` which runs from the initializer) rejects unknown strategies, a list whose strategies all need setting up first (no account could sign in to set one up), and lets each strategy check what it needs: TOTP warns without `encrypted_token`. Checks are for mistakes nothing else would show (plain text secrets); a missing gem fails loudly on its own, so it isn't checked. A correct password in such a scope goes through `aikotoba_begin_sign_in` ([authenticatable.rb](../app/controllers/concerns/aikotoba/authenticatable.rb)): no `Account::Session` yet, the account id, the strategy's key and an expiry in the Rails session (`<session_key>_two_factor`, read and written only through `Aikotoba::Account::TwoFactor::ChallengeStore` in [challenge_store.rb](../app/models/aikotoba/account/two_factor/challenge_store.rb), which `Authenticatable#aikotoba_two_factor_challenge_store` builds; keep that shape out of the controllers and the concern, which is included into every host app controller), and the code plus its attempt count in `Account::TwoFactor::EmailOtpCode`. Controllers and the sign in helpers only ever go through `account.two_factor` (an `Account::TwoFactor`, [two_factor.rb](../app/models/aikotoba/account/two_factor.rb): `start!` / `authenticate(code, strategy:, target_type_name:)` (true or false: the caller already has the account) / `challenge_active?(strategy:, target_type_name:)`). `Account` holds only that reader; what a second factor does stays in `Account::TwoFactor` and the strategies, per the ownership principle. `TwoFactor#strategy_for(scope.two_factor_strategies)` picks the first strategy the account can use (`#usable?`: TOTP once set up, `email_otp` always). `TwoFactor` checks in the database that the account can still sign in to the scope (it may have been locked since the password step), then dispatches through its `STRATEGIES` registry (never `constantize` the key read back from the session); `Account::TwoFactor::EmailOtp` and `Account::TwoFactor::Totp` are the strategies. Strategies and their records live under `Account::TwoFactor::` (`app/models/aikotoba/account/two_factor/`), not directly under `Account` like the first factor's classes. Since `TwoFactor` is not a model, a record nested there sets `self.table_name` itself (Rails would infer `email_otp_codes`, dropping the `aikotoba_account_` prefix) and `Account`'s `optional_has_one` for it names its `class_name`. A new one (recovery codes) subclasses `Account::TwoFactor::Base` ([base.rb](../app/models/aikotoba/account/two_factor/base.rb)) and implements its abstract methods (`ABSTRACT_CLASS_METHODS`: `enrollment_required?`; `ABSTRACT_INSTANCE_METHODS`: `usable?` / `start!` / `authenticate(code, target_type_name:)` / `challenge_active?` / `challenge_expiry`); `validate_configuration!(scope_names)` is the one optional hook. Don't give an abstract method a default in Base: a default would hide a strategy that forgot it. Base defines each one to raise `NotImplementedError`, so `respond_to?` can't spot a missing one; `Account::TwoFactorTest` asks each method's owner to find one left to Base, for every registered strategy. That is a test, not a boot check, on purpose: `STRATEGIES` is the engine's own, so a strategy can't reach an app without passing it. Add a boot check only if apps can ever register strategies themselves. Count a wrong answer with Base's `authentication_failed!` (failed_attempts plus Lockable, the same steps as a wrong password; check `@account.locked?` afterwards if the strategy needs to know), so every strategy locks the same way. The strategy is registered in `STRATEGIES`, has a `two_factors/_<key>.html.erb` partial submitting `two_factor[code]`, and an entry in the test helper's `TWO_FACTOR_TEST_CODES`; `Account::TwoFactorTest` checks every registered one for the Base contract and the partial. Don't reference a concrete strategy from the sign in path (`SessionsController`, `TwoFactorsController`, the helpers); a strategy's own set up page (`TotpsController`) is the exception. TOTP reaches its gems only through `TotpCredential::Algorithm` and `TotpCredential::QrCode`, which `require` them when built, never at load time, since apps not offering it don't have the gems and `app/models` is eager loaded; `TotpCredential` takes them as `algorithm_class:` / `qr_code_class:`, like `PasswordHash`'s `algorithm_class:`, and generates the secret itself with `SecureRandom`. Keep the code and the attempts in the database: a cookie session can be replayed to undo a count or reuse a code. `failed_attempts` is reset in exactly one place, `Account::Session.start!`: no credential check (`PasswordHash.authenticate_by`, `EmailOtp`, `Totp`) resets it on a match, so re-entering the password can't reset the count Lockable reads, whichever controller checked it. Don't add a reset back to a credential check, and don't make callers opt out of one. `Account::TwoFactor::EmailOtp` and `Account::TwoFactor::Totp` count each wrong code as a failed sign in; TOTP has no per-code limit, and records the start of the last accepted time step (`last_otp_at`, a datetime like Rodauth's `last_use`) so a code is accepted once. `aikotoba_sign_in` keeps meaning "start a session now" and never asks for a code, so in a scope that requires one it raises `Errors::TwoFactorRequired` unless the caller passes `two_factor: :verified` (`TwoFactorsController`); an engine controller that signs in has to pass it or go through `aikotoba_begin_sign_in`. `test/controllers/direct_sign_in_test.rb` covers it through `test/dummy`'s `DirectSignInsController`. `ChallengeStore#clear` must run before `aikotoba_sign_in`, whose session fixation protection copies the old session's values.

- `lib/aikotoba/` holds what has to exist while the app boots, before autoloading: the configuration and scopes (read by initializers and `config/routes.rb`), events, errors, constraints and the test helpers. It is not "code without domain logic" (`Scope` has plenty). A class only used while handling requests, especially one that calls into the models, goes under `app/` (autoloaded and reloaded in development) instead: `Account::TwoFactor::ChallengeStore` is in `app/models` for that reason, though it wraps the Rails session.
- Route availability (`sign_up`, `confirm`, `unlock`, `recover`) is gated by config (`Aikotoba.registerable`, `confirmable`, `lockable`, `recoverable`) via constraints.
- `sign_up` is additionally never routed for a scope that sets `authenticate_for` (`Aikotoba::Scope#registerable?`, shared by `config/routes.rb` and the sign in page's link). The generic form can't build a typed `authenticate_target`, and a public form that did would let anyone create e.g. an Admin.
- Token endpoints (confirm/unlock/recover) filter by the scope's `authenticate_for` via `Account.for_target_type` (the type part of `authenticatable`, shared with sign in), on both the send and the token side. `AccountMailer` builds links for the account's own scope via `Aikotoba.scopes.name_for(authenticate_target_type)`, since emails render in a job with no request. That mapping relies on each `authenticate_for` belonging to one scope only, which `Aikotoba.scopes.validate!` enforces (from `add_scope` and the engine's `config.after_initialize`, not `config/routes.rb`, since Rails 8 draws routes lazily in development/test).
- Scopes are `Aikotoba::Scopes` (all scopes, keyed by name: `add`, `name_for`, `validate!`) of `Aikotoba::Scope` (one scope's settings: `registerable?`, `for?(type)`) in [lib/aikotoba/scopes.rb](../lib/aikotoba/scopes.rb) / [lib/aikotoba/scope.rb](../lib/aikotoba/scope.rb). Both are still `HashWithIndifferentAccess` subclasses, so the documented `[:key]` reads and writes keep working; put new per-scope or cross-scope rules there rather than as `Aikotoba.xxx(scope_config)` helpers. `Scopes#name_for_path(path)` is the single definition of "this request belongs to this scope": the first added scope whose `Scope#covers?` the path, else the default. `Scopable` resolves every request with it, and `validate!` checks every route with it, so don't match request paths against scopes anywhere else. The path is relative to the engine's mount point (`Scopable#aikotoba_scope_path`): `path_info` for controllers in the engine's namespace (`_routes` is the engine's), and, for every other request, the path the app sees (`request.path` minus the app's own SCRIPT_NAME, `original_script_name`) minus the mount point. That covers requests the host app routes, including host-routed subclasses of Aikotoba controllers, and controllers of another engine built on the host app's `ApplicationController` (a jobs dashboard mounted at `/admin/jobs`), whose `path_info` is relative to that engine's mount point (`/`) and would put them in the default scope (`Aikotoba::ScopableOtherEngineTest`). Host-routed subclasses are why it checks `_routes` rather than `is_a?(Aikotoba::ApplicationController)`. `request.routes` can't tell them apart either: an engine mounted ahead of a host route leaves it set to the engine's routes when the request falls through. `config/routes.rb` draws every path setting through `Scope#route_path(key)`, which keeps a path already under `root_path` and prefixes any other with it, so a path inherited from the default scope still lands in its own scope. Only routed paths go through it; redirect targets such as `after_sign_in_path` may point anywhere. `Scopes#warn_rewritten_paths` (engine `after_initialize`) logs a warning only for an absolute path set on the scope itself that gets prefixed; inherited and relative ones are prefixed silently by design. `Scopes#validate!` rejects an added scope unless `Scope#valid_root_path?` (an absolute path with at least one segment): `/` (set, or inherited from the default scope by `add_scope`) would make `covers?` match every request, host app pages included, and a malformed one such as `admin` or `/admin//` would match none. It also rejects a route a scope draws that `name_for_path` would serve as another scope (two added scopes at the same `root_path`, one under a scope added before it, a default scope path under an added `root_path`), and an added scope without its own non-blank `session_key`, since scopes sharing a session cookie read each other's sessions.
- Scope settings are only reachable through `Aikotoba.default_scope[:key]` / `Aikotoba.scopes[:name][:key]`; the old top-level accessors (e.g., `Aikotoba.sign_in_path`) were removed.

If any part is unclear or feels incomplete (e.g., preferred way to boot the dummy app in your environment, or project-specific override points), tell me and I’ll refine this doc.
