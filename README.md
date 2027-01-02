# dox

The `dox` command line tool. It creates projects and files, runs the dev server, builds for production and runs migrations.

[![pub package](https://img.shields.io/pub/v/dox.svg)](https://pub.dev/packages/dox)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/dartondox/dox-cli/blob/main/LICENSE)

Part of [Dox](https://dartondox.dev), a web backend framework for Dart.
Source code: [github.com/dartondox/dox-cli](https://github.com/dartondox/dox-cli).

## Install

```bash
dart pub global activate dox
```

If your shell can not find `dox`, add `$HOME/.pub-cache/bin` to your `PATH`.

`dox update` installs the newest version with the same major version. It updates only the CLI. To update your app, use [`dox project:upgrade`](#upgrade-your-app).

## Use it

```bash
dox create my_app            # a new project from the starter template
cd my_app
dart pub get
dox s                        # dev server, hot reloads or restarts when a file changes
```

`dox create` also makes the `.env` file with a new `APP_KEY`. Do not copy `.env.example` over it, or you lose that key.

## Commands

| Command | What it does |
| --- | --- |
| `dox create <name>` | create a new project |
| `dox serve` (or `dox s`) `[--ignore-build-runner] [--no-reload]` | start the dev server with `build_runner watch`. A change in `lib/app/` hot reloads, other changes restart the server |
| `dox build` | build the native (AOT) bundle into `build/bundle` |
| `dox make:controller <name> [-r] [--api] [--model=<model>]` | create a controller. `-r` makes a resource controller, `--api` one without `create` and `edit`, `--model` one that uses the model |
| `dox make:model <name> [-m] [-c] [-r] [-f] [-s] [-a] [--api]` | create a model. `-m` migration, `-c` controller, `-r` resource controller, `--api` API resource controller, `-f` factory, `-s` seeder, `-a` all of them (`-m -f -s -r`). Join flags like `-mcr` |
| `dox make:dto <name>` | create a DTO (typed, checked input) |
| `dox make:job <name>` | create a queue job |
| `dox queue:work` | run the queue worker (also `queue:failed`, `queue:retry`, `queue:forget`, `queue:flush`, `queue:clear`, `queue:restart`, `queue:prune-failed`, `queue:prune-batches`). `dox help <command>` lists the flags |
| `dox schedule:work` | run the scheduler (also `schedule:run`, `schedule:list`, `schedule:test`, `schedule:clear-cache`) |
| `dox make:migration <name> [--sql]` | create a Dart or SQL migration |
| `dox migration:run` (or `dox migrate`) | run new migrations |
| `dox migration:rollback [--step=N] [--batch=N]` | undo the last batch, the last N migrations, or batch N only |
| `dox migration:fresh [--seed]` | drop all tables, then run all migrations |
| `dox make:factory <model>` / `dox make:seeder <name>` | create a model factory or a seeder |
| `dox db:seed [--class=<name>]` | run the seeders |
| `dox key:generate` | make a new `APP_KEY` (`--show` prints one and writes nothing; in production it asks first, `--force` skips the question) |
| `dox env:generate` / `dox env:check` | make or check the typed env class. `env:generate` reads `.env.example`, which is in git: never put a real secret there, and read the made class before you commit it. `env:check` checks with `envExpand` off; `env:check --expand` checks with it on |
| `dox openapi:generate [dir]` | write `openapi.json` and `openapi.yaml` |
| `dox make:feature <spec.yaml> [--dry-run]` | write a full feature from a spec file, see [Make a feature](#make-a-feature) |
| `dox project:upgrade [--dry-run]` | move your app to a new version of Dox, see [Upgrade your app](#upgrade-your-app) |
| `dox describe [part] [--model=<name>] [--pretty]` | print the routes, models, packages and migrations of the app as JSON, for AI agents |
| `dox describe:check <file>` | compare the routes with a file that `dox describe routes --pretty` wrote before. Exit code 1 when a change breaks a client, for example a removed route, response field or request field. For your CI. Run `dox build_runner:build` first |
| `dox route:list [--json]` | list every route of the app, without starting the server |

Run `dox help` for all commands.

## Make a feature

`dox make:feature` reads a short spec file and writes the models, migrations, DTOs, controllers, routes and tests. The same spec always gives the same code. The OpenAPI docs come from the controllers and the DTOs.

```yaml title="specs/orders.yaml"
models:
  customer:
    fields:
      name: string|trim|max:100
      email: string|email|unique
    has_many: [order]
  order:
    fields:
      reference: string|max:50|unique
      status: string|in:draft,paid|default:draft
      total: double|min:0
      note: text|nullable
    belongs_to: [customer]
    routes: [index, show, store]
    auth: true
```

```bash
dox make:feature specs/orders.yaml --dry-run   # list the files, write nothing
dox make:feature specs/orders.yaml
dox build_runner:build
dart test
```

| Key | Meaning |
| --- | --- |
| `fields` | The fields, in snake_case. A field is a type and its rules, with `\|` between them. |
| `belongs_to` | The parents. A parent is in the spec or in `lib/app/models`. Add `\|nullable` for an optional parent. Add `\|cascade` to delete the rows together with the parent. |
| `has_many` | The children. Each child must be in the spec and must have the `belongs_to`. |
| `routes` | `index`, `show`, `store`, `update` and `destroy`. The default is all of them. |
| `auth` | `true` puts `AuthMiddleware` on all the routes of the model. This needs `dox add auth`. The default is `false`, and then the routes are open to everyone. |

- Types: `string`, `text`, `int`, `bigint`, `double`, `bool` and `datetime`.
- Rules for all types: `nullable`, `unique`, `hidden` and `default:<value>`. `hidden` keeps the field out of the JSON. A `text`, a `bool` and a field with `in` can not be `unique`. A `datetime` field can not have a default.
- Rules for text: `email`, `url`, `uuid`, `trim`, `in:a,b`, `min:<length>` and `max:<length>`.
- Rules for numbers: `min:<value>` and `max:<value>`.

A field is required if it has no `nullable` and no `default`.

The command stops if Dart or Dox already uses a name, like a model `session` or a field `first`.

A delete answers 409 if a child in the spec still needs the row.

An update replaces all the fields. A field that is not in the body gets its default or no value. A `hidden` field with `nullable` or a default keeps its old value, because the client can not see it. A `hidden` field with none of these must be in each update.

`index` and `show` also give the parents, and `show` gives the children. Open routes leave out a model of the spec that has `auth: true`. A parent that is only in the app is not left out. If this parent is `user` and the routes are open, everyone can read the fields of the user that are not hidden. `auth` makes sure that there is a user. It does not check who owns the row.

A field with the name `password` is saved as plain text. Use `Hash.makeAsync` in the controller.

The command never changes your code. It only writes `db/migration/migrations.dart` again, which is a generated list. To add a model, put it in the spec and run the command again. If an old model needs a change for the new one, the command prints the lines that you must add. If you change a field in the spec, change the code and add a migration yourself. If you set `auth: true` for an old model, its routes stay open until you add the lines that the command prints.

The command knows only the models of the spec and their parents. If a delete also removes rows of a model that is not in the spec, look at the parents of that model yourself.

The tests use the database of `.env`. They delete the rows that they make. The tests make no rows for a model if a required parent is not in the spec, or if a `unique` field has less than 10000 possible values.

## Upgrade your app

`dox project:upgrade` moves an app with Dox 3 to Dox 3.3 or later. Commit your work first, so that you can see each change with `git diff`.

```bash
dox update                       # the newest CLI
cd my_app
dox project:upgrade --dry-run    # show the plan, change nothing
dox project:upgrade
dart test
```

The command does these steps:

1. It gets the newest versions of the Dox packages that work together, and writes them in `pubspec.yaml`. It does not change a package that comes from a path or from git.
2. For an app with Dox 3.0 or 3.1, it adds `dox_queue_database` if the app has the tables of the database queue, and changes the provider and the migration of the queue. If it does not find the provider, it tells you. It also changes the old builder name in `build.yaml`.
3. It runs build_runner, if your app uses it.
4. It runs `dart analyze`.
5. It shows what you must check by hand, for example code that needs the native server.

If your app can not get dox_core 3.3.0, the command puts `pubspec.yaml` and `pubspec.lock` back and gives exit code 1. If build_runner or `dart analyze` finds an error, the new versions stay and the exit code is 1. Correct the error, then run the command again.

If you stop the command before it is complete, put your files back with git and start again.

The command does not upgrade an app in a pub workspace.

## Documentation

- [Dox CLI](https://dartondox.dev/latest/digging-deeper/dox-cli/)
- [CLI reference](https://dartondox.dev/latest/reference/cli/)
- [API reference](https://pub.dev/documentation/dox/latest/)

## Release

Push a `v<version>` tag on `main`.
The tag must match `version` in `pubspec.yaml` and `lib/src/version.dart`.
The Release workflow publishes the package to pub.dev.

## License

MIT. See [LICENSE](https://github.com/dartondox/dox-cli/blob/main/LICENSE).
