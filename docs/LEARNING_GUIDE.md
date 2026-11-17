# A guided tour of Briefly

This guide explains how the pieces fit together, using the code in this repository. Start with the full path a video takes through the app, then follow the links into each technology.

## The request-to-Brief path

When you submit a URL, Rails handles the web request quickly. It validates the URL, saves an `AnalysisRequest` row, and asks Active Job to enqueue a job. Solid Queue writes that job to SQLite. The separate `jobs` process picks it up, calls Gemini through `GeminiAdapter`, and saves the result as a `Brief`.

```text
Browser -> Rails route/controller -> AnalysisRequest + SQLite
                                     |
                                     +-> Active Job -> Solid Queue (SQLite)
                                                           |
                                                    jobs process
                                                           |
                                                  GeminiAdapter -> Gemini API
                                                           |
                                            GeneratedBrief -> Brief + SQLite
                                                           |
Browser <- Rails renders saved Brief <---------------------+
```

The important separation is between accepting the request and doing the slow provider call. A web request can finish while Gemini is still working.

## Rails: routes, controllers, models, and views

Rails is the web framework that connects an HTTP request to application code and a response. Briefly uses the traditional Rails pattern:

- **Routes** map URLs and HTTP methods to controller actions. For example, `POST /analysis_requests` maps to `AnalysisRequestsController#create` in [config/routes.rb](../config/routes.rb).
- **Controllers** coordinate one request. `AnalysisRequestsController#create` validates and saves the request, then enqueues the job.
- **Models** represent and validate stored data. `AnalysisRequest` and `Brief` are Active Record models.
- **Views** are HTML templates. `app/views/workspace/show.html.erb` renders the form, request history, library, and currently open Brief.

In other words, a route is the address book, a controller is the request coordinator, a model protects the data rules, and a view is the page the browser receives.

When you add a new action, the usual path is: add a route, implement a controller action, use a model method for data rules, and render or redirect from the action. Keep provider HTTP calls out of controllers so the web layer stays small.

## AnalysisRequest and Brief: two different records

An `AnalysisRequest` records the work and its progress: `queued`, `processing`, `completed`, `failed`, or `cancelled`. A `Brief` is the saved output after successful generation. This split lets the app show errors and progress even when no Brief was created.

For example, the model checks that a URL points to a supported YouTube video:

```ruby
# app/models/analysis_request.rb
validate :source_url_is_a_public_youtube_video
```

Rails runs this validation when the controller calls `save`. If the URL is invalid, `save` returns false and the errors can be shown in the form. The model also owns transitions such as archiving and retrying, rather than spreading those rules across views.

`Brief` has a `before_update` callback that rejects edits. That keeps generated text as a record of what the model produced. Archiving changes the associated request's state; it does not rewrite the Brief.

## SQLite and migrations

SQLite is a relational database stored in a local file. Development data lives at `storage/development.sqlite3`; tests use a separate database file. No database server needs to be installed or started.

A **migration** is a versioned change to the database structure. Files in `db/migrate/` describe changes such as creating the `analysis_requests` and `briefs` tables. Run them with:

```sh
bin/rails db:prepare
```

`db/schema.rb` is Rails' current snapshot of the database structure. Normally, edit or add a migration and let Rails update the schema; do not hand-edit the schema snapshot.

Briefly also uses a unique SQLite index for `active_slot`. The model assigns the same slot to queued or processing work, while the unique index ensures the database itself rejects a second active request. This is stronger than checking only in the page: two nearly simultaneous requests cannot both take the slot.

## Asynchronous work: Active Job and Solid Queue

Gemini can take seconds or minutes. If Rails waited for the entire call inside the form submission, the browser would wait too, and a timeout could make completed work hard to recover. Briefly enqueues the work and returns a response immediately.

**Active Job** is Rails' common interface for background jobs. The app asks it to schedule work without depending on a specific queue implementation:

```ruby
GenerateBriefJob.perform_later(@analysis_request.id)
```

`perform_later` means “put this job in the queue.” The job class is [app/jobs/generate_brief_job.rb](../app/jobs/generate_brief_job.rb). Its `perform` method claims the request, calls the adapter, and records completion or failure.

**Solid Queue** is the queue implementation Briefly uses. It stores job records in SQLite, so queued work survives a Rails web-process restart. The `jobs` entry in [Procfile.dev](../Procfile.dev) starts the worker process with `bin/jobs start`. `bin/dev` starts the web server, job worker, and CSS watcher together.

The browser request and the queued job are separate timelines:

```ruby
# Controller: save first, enqueue second, respond to the browser.
@analysis_request.save
GenerateBriefJob.perform_later(@analysis_request.id)
redirect_to workspace_path, notice: "Analysis request queued."
```

The database row is saved before the job runs. If generation fails, the row remains and can display its failure. Briefly retries a temporary Gemini failure once automatically, then shows a manual retry; invalid or inaccessible sources are terminal failures.

## GeminiAdapter: an API boundary

An **adapter** is a small wrapper around an external system. [app/services/gemini_adapter.rb](../app/services/gemini_adapter.rb) knows Gemini's endpoint, authentication header, request JSON, response format, and provider errors. The job speaks in Briefly's terms (`analyze` and `GeneratedBrief`) rather than managing raw HTTP itself.

The adapter sends the key in a server-to-server HTTP header and sends the video URL plus prompt as input. It parses the JSON response into a `GeneratedBrief`, a value object used to validate the response before it becomes a database record.

The adapter maps provider problems into two kinds:

- `TerminalError`: the request cannot succeed as submitted, such as a private or inaccessible video.
- `RetryableError`: the problem may clear, such as a quota response, timeout, or malformed provider output.

The job handles those categories differently, which keeps retry policy in one place. Integration tests substitute a fake adapter; adapter tests use WebMock to exercise the HTTP boundary with canned responses. Neither calls Google. This is testing at a **seam**: replace or intercept the boundary where the app talks to an external service.

## API keys and environment variables

The Gemini key is a secret. Briefly reads `ENV["GEMINI_API_KEY"]` on the server; the key is not included in HTML or JavaScript. For local development, put it in `.env`:

```dotenv
GEMINI_API_KEY=your-key
GEMINI_MODEL=gemini-3.6-flash
```

Foreman loads `.env` when `bin/dev` starts. Restart the processes after changing the key. The file is listed in `.gitignore`, so it should remain on your computer and should not appear in a commit. Use `.env.example` as the safe template; it contains no working key.

## Rails session: why one small piece remains

The password gate has been removed. Rails still uses its normal cookie-backed session for one workflow detail: after a queued analysis completes, the app remembers which request to open in the workspace. A session stores small per-browser values between requests. Here it stores an Analysis Request ID, not the Gemini key or Brief content.

## Tailwind CSS and the development processes

The page templates contain Tailwind utility classes such as `rounded-xl` and `text-slate-600`. Tailwind scans the templates and builds the CSS file used by the browser. `yarn build:css` creates a one-time build; the `css` process in `Procfile.dev` watches and rebuilds while you work.

`bin/dev` uses Foreman to run the three entries in `Procfile.dev` together. Docker Compose is an optional way to package the Ruby and Node development tools; it is not required by the app's architecture.

## How to explore and change the app

Useful places to start:

1. [config/routes.rb](../config/routes.rb) — see which URLs the app accepts.
2. [app/controllers/analysis_requests_controller.rb](../app/controllers/analysis_requests_controller.rb) — follow the form submission.
3. [app/models/analysis_request.rb](../app/models/analysis_request.rb) — inspect validation and lifecycle rules.
4. [app/jobs/generate_brief_job.rb](../app/jobs/generate_brief_job.rb) — follow background generation and retries.
5. [app/services/gemini_adapter.rb](../app/services/gemini_adapter.rb) — inspect the external API boundary.
6. [app/models/brief.rb](../app/models/brief.rb) and [app/views/workspace/show.html.erb](../app/views/workspace/show.html.erb) — see how output is saved and displayed.

To change the Gemini prompt, edit `GeminiAdapter#prompt`. To change what the model must return, update the response schema and the `GeneratedBrief` validation together. To change how often work retries, edit the constants and failure handling in `GenerateBriefJob`. To change a saved field, create a migration, update the model and adapter, and adjust the relevant tests.

Run the suite with `bin/rails test`. Integration tests use a fake adapter, and the direct HTTP tests use WebMock stubs. Test runs should not consume API quota or require a provider key.
