# Almaktabah (Tasfiya)

This is the README for Almaktabah application.

## Contributing

- Fork and clone the repository.
- Run `bundle install` to install dependencies.
- Install pre-commit hooks: `bundle exec overcommit --install`.
- Set up the database with `bin/setup`.
- Start the server with `bin/dev`.
- Make your changes in a new branch.
- Ensure tests pass with `bundle exec rspec`.
- (Optional) Seed the database with `bin/rails db:seed` for sample data.
- Follow the code style using `bundle exec rubocop` (enforced via pre-commit hook).
- Submit a pull request.

## Search API

Every site answers searches of its published content in JSON, without a key:

```sh
curl -G https://3ilm.org/api/search --data-urlencode 'q=زكاة الفطر' -d type=fatwa
```

| Parameter | Meaning |
|---|---|
| `q` | Required, up to 200 characters |
| `type` | `news`, `fatwa`, `lecture`, `series`, `article` or `book`; all when absent |
| `scholar` | The scholar's exact name, as in the results |
| `page` | 1 to 50 |
| `per_page` | 1 to 20, 10 by default |

`exact` is `false` when nothing matched every word and the results only come
close to the query. Errors carry an `error` message: 400 for a bad parameter,
404 for an unknown site, 429 past 60 requests a minute from one address, 503
when the search engine is down.

## Releasing

The pipeline is the only path to production. Staging and production change
only through two GitHub Actions workflows:

- **Deployment** runs after CI passes on `main`: it builds the app image once,
  deploys it to staging, smoke checks staging, then deploys the same image to
  production. It only ever deploys the tip of `main`: when commits land close
  together and an older one's CI finishes last, its run skips (a notice in the
  log) and the tip's run deploys it once the tip is green. Re-running an old
  Deployment run therefore deploys nothing; use Rollback to go back. A
  `[skip ci]` commit on `main` gets no Deployment and holds back the commits
  before it until the next commit with CI lands, so don't use it on `main`.
- **Rollback** boots a previous release on demand (see below).

Accessories (Typesense, Litestream) are part of that: change their config in
`config/deploy.yml` or `kamal_config/deploy.staging.yml` and merge, and the
next deployment reboots the ones whose config changed. Don't run `kamal
deploy`, `kamal accessory reboot` or other changing `kamal` commands against
the servers from a laptop: the release would be one CI never checked, and the
repository would no longer describe what runs. Read-only commands (`kamal app
logs`, `kamal app details`, `kamal accessory details`) are fine.

The one manual step is upgrading kamal-proxy on the host when a Kamal upgrade
requires a newer proxy (`kamal deploy` then fails with "kamal-proxy version …
is too old"). It restarts the proxy, a brief outage for every site on the host.

## Stop the line

When CI or Deployment fails on `main`, the **Main status** workflow opens a
"main is red" issue (or comments on the open one), which notifies everyone
watching the repository. A red `main` is fixed or reverted before any other
change merges: until it is green, nothing reaches production. The issue closes
itself on the next successful deployment.

## Rolling back a release

Run the **Rollback** workflow (Actions → Rollback → Run workflow) and pick the
environment:

1. Leave `version` empty first: the run lists the app containers on the host.
   Each release is tagged with its full git SHA; Kamal keeps the last 5, so
   only those can be rolled back to. The SHAs of past releases are also in the
   Deployment runs' history.
2. Run it again with that SHA as `version`. The run fails if the host is not
   running that version afterwards.

A rollback only swaps the app containers; the database stays as it is.
That makes two rules matter:

- **Migrations must work with the previous release.** Change the schema in
  backwards-compatible steps (expand, then contract in a later release): add
  columns and tables before code uses them, and drop or rename them only once
  no deployed release reads them. Then the previous release can run against
  the migrated database.
- **Restore from Litestream instead** when the bad release damaged data, or ran
  a migration the previous release cannot run against. Rolling the code back
  does not undo either.

The next green `main` deploys again, so fix or revert the bad commit on
`main` after rolling back.

## Admin Dashboard

The application includes an admin dashboard powered by [Avo](https://avohq.io/). The dashboard is protected and only accessible to admin users.

The admin dashboard is available at `/avo` and requires admin user credentials to access.

## Managing Admin Users

To create or promote a user to admin, use the following rake task:

```bash
# Create a new user with admin privileges
rails runner "User.create!(email: 'admin@example.com', password: 'password123', password_confirmation: 'password123', admin: true)"

# Promote an existing user to admin
bin/rake users:make_admin[user@example.com]

# List all admin users
bin/rake users:list_admins
```

## Styling Framework

This application uses **Tailwind CSS 4** with **daisyUI** for styling and UI components. Propshaft will automatically handle the asset pipeline for these files. If the changes are not reflected, run `bin/rails assets:clobber` to clear compiled assets.

### Upgrading daisyUI

For upgrading daisyUI, we use the bundle file method. Follow these steps from the [daisyUI Rails installation guide](https://daisyui.com/docs/install/rails/):

1. Download the latest daisyUI bundle files:

   ```bash
   curl -sLo app/assets/tailwind/daisyui.js https://github.com/saadeghi/daisyui/releases/latest/download/daisyui.js
   curl -sLo app/assets/tailwind/daisyui-theme.js https://github.com/saadeghi/daisyui/releases/latest/download/daisyui-theme.js
   ```
