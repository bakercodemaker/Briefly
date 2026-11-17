# Briefly

Briefly turns a public YouTube video into a detailed, source-based reading brief. Paste a video link, let Gemini analyze it in the background, then read or revisit the saved result in your local library.

This is a small portfolio project built with Ruby on Rails. It runs on your computer and stores its data in SQLite. There is no account or password screen. The source code can be shared on GitHub, but keep the running app on your own machine; it is not set up for public hosting. Your `.env` file and local database are excluded from Git.

**From video to brief:** YouTube URL → Solid Queue job → Gemini → saved Brief

![Completed Brief](docs/screenshots/completed-brief.png)

### Start with the code

[Background job](app/jobs/generate_brief_job.rb) · [Gemini HTTP adapter](app/services/gemini_adapter.rb) · [Adapter tests](test/services/gemini_adapter_test.rb)

<details>
<summary>Read a sample brief excerpt</summary>

This fictional example illustrates the output format. It is not a real Gemini response.

**Source:** A short walkthrough of moving report generation out of a web request.

**Overview:** The walkthrough follows a report request from submission to completion. The web request records the work, while a separate worker generates the report.

**Key conclusions:**

- The user can leave the page while the report is generated.
- Saving the request and its status gives the interface a way to show progress and explain failures.
- Background processing is useful when work is slow, but callers still need to know whether it eventually succeeded.

</details>

## Run it locally

You will need Ruby 4.0.10, Node.js 20.11.1 or a compatible later 20.x release, Bundler, and Yarn. The versions used by the project are recorded in `.ruby-version` and `.node-version`.

```sh
git clone https://github.com/bakercodemaker/Briefly.git
cd briefly
cp .env.example .env
```

Open `.env` and add your Gemini API key:

```dotenv
GEMINI_API_KEY=your-new-key-here
```

Then install and prepare the app:

```sh
bundle install
yarn install
bin/rails db:prepare
yarn build:css
bin/dev
```

Visit <http://localhost:3000>. `bin/dev` starts the Rails web server, the background jobs process (`bin/jobs start`), and the CSS watcher. Stop all three with Ctrl+C.

Docker is optional. If you prefer it, copy `.env.example` to `.env`, set the key there, then run `docker compose up --build` and open the same local address.

## Changing your Gemini key

Create and manage keys from the [Google AI Studio API Keys page](https://aistudio.google.com/app/apikey). Change `GEMINI_API_KEY` in your local `.env` file, then restart `bin/dev`. Rails reads the key on the server; it is never sent to browser code. `.env` is ignored by Git, so do not paste a real key into this README, a commit, or a screenshot. `GEMINI_MODEL` in the same file selects the model; if omitted, the app uses `gemini-3.6-flash`.

To rotate a key, create a new key in AI Studio, replace the value in `.env`, restart Briefly, and confirm generation works. Then delete the old key in AI Studio. Google’s [key guide](https://ai.google.dev/gemini-api/docs/api-key) has current key type and migration details.

Briefly can open saved Briefs without an API key. A key is needed to submit a new analysis. Gemini processes the public YouTube URL you submit, and its output can be incomplete or wrong. Briefs are not independent fact-checking or verified advice.

## How a video becomes a Brief

```mermaid
flowchart LR
    A[You paste a YouTube URL] --> B[Rails validates and saves an Analysis Request]
    B --> C[Solid Queue stores a background job in SQLite]
    C --> D[Jobs process claims the job]
    D --> E[Gemini adapter sends the URL and prompt to Gemini]
    E --> F[Gemini returns structured Brief data]
    F --> G[Rails saves the Brief in SQLite]
    G --> H[You read it in the workspace]
    E -. temporary failure .-> C
```

See [the learning guide](docs/LEARNING_GUIDE.md) for a friendly tour of Rails, SQLite, Solid Queue, background jobs, the Gemini adapter, retries, and the code that connects them.

## A few project choices

- Rails renders the pages and handles the form, validation, and saved records.
- SQLite keeps the Briefs and queued jobs on your machine.
- Solid Queue makes generation continue outside the web request and keeps queued work if the server restarts.
- The Gemini adapter keeps provider-specific HTTP details in one replaceable class.
- Generated Briefs are saved as read-only records. You can archive them without changing their content.

To run the automated checks, use `bin/rails test`. Integration tests use a fake Gemini adapter; adapter tests use WebMock to exercise HTTP requests without a real API key or network access.

## Checks on GitHub

The workflow in `.github/workflows/ci.yml` runs when you open or update a pull request, and when code is pushed to `main`. It runs Rails security scans, RuboCop, and the test suite. It uses a dummy Gemini key and blocks outbound network requests, so GitHub does not need your real API key.

To see a run, open the repository on GitHub, choose **Actions**, then open the latest **CI** run. Select a job to see its steps and logs. Fix a failing step, push the changes, and GitHub starts a new run. GitHub’s [workflow run guide](https://docs.github.com/en/actions/how-tos/monitor-workflows/view-workflow-run-history) has screenshots of the run and log screens. To require checks before merging, open **Settings → Rules → Rulesets**, create a branch ruleset for `main`, enable **Require status checks to pass**, and select `scan_ruby`, `lint`, and `test`. See GitHub’s [ruleset instructions](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository) for details.
