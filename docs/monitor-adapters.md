# Connect your repositories, reviews and CI

During installation and whenever you add a project, run `./scripts/Get-PipelinePolicySetup.ps1`. Record the answers in private `config/agents.local.json`. Ask for the project name, the Git URLs, the reviewer login on each host and the URL of each pipeline, including which ones deploy. Accept an explicit opt-out. Never request tokens in chat.

## Match the links

| Service | Link to request | Configuration |
|---|---|---|
| Azure DevOps | Definition page for each build or deployment | Existing Azure repository and definition IDs. Keep queue permission separate. |
| GitHub Actions | `https://github.com/team/app/actions/workflows/build.yml` | `github-actions` and one entry per workflow |
| GitLab CI | `https://git.example/group/subgroup/app/-/pipelines` | `gitlab` with the project pipelines URL |
| Jenkins, TeamCity, Bitbucket or another CI | The build page and a compatible read-only adapter endpoint | `json-feed` with both `url` and `apiUrl`. A web page by itself cannot provide machine-readable run data. |

The Git host is a separate choice. The scheduled monitor finds review requests on Azure DevOps, GitHub, GitLab or a compatible review feed. For GitLab and review feeds supply a clean HTTPS clone URL, repository name, the exact reviewer login, an existing local Git credential helper and a matching credential profile with `mode=none` for public data or `mode=environment` and `environmentVariable` for a read-only token. GitLab uses the private token header. Other HTTP adapters use bearer authorization. The Git host and the CI service may have different credentials. Confirm the trusted API host before selecting a variable. Never put secrets in links, logs or configuration.

## Example

A repository named `web-app` can use GitLab for code and another service for CI. Insert this entry into `pipeline.repositories` and select `observe-only` for initial setup. For GitHub Actions or GitLab CI change the provider and URL, then omit `apiUrl`. Choose a stable positive numeric ID per definition. Use one CI adapter per repository, with a combined feed for mixed providers. All listed pipelines must finish successfully for the exact branch and commit.

```json
{
  "repositoryId": "web-app",
  "provider": "json-feed",
  "definitionIds": [21],
  "deploymentDefinitionIds": [],
  "autoQueueDefinitionIds": [],
  "pipelines": [{
    "id": 21,
    "name": "Web checks",
    "url": "https://ci.example/jobs/web",
    "apiUrl": "https://adapter.example/ci/web",
    "tokenEnvironment": "WEB_CI_READ"
  }]
}
```

```mermaid
flowchart LR
  A[Git URL and reviewer] --> B[Assigned reviews]
  B --> C[Verify source and target commits]
  C --> D[Local report]
  E[CI link and repository] --> F[Read matching runs]
  F --> G{All pipelines successful on this exact revision?}
  G -->|Yes| H[Record evidence]
  G -->|No| I[Wait or investigate]
```

## Read-only adapter contract

Use HTTPS JSON endpoints without URL credentials, redirects or query parameters in configuration. The client adds the query fields below. The adapter translates the chosen service's responses and must filter by repository. Do not proxy a browser session. Give the adapter only read access. Return the newest matching runs including pending attempts. Use UTC timestamps, positive numeric IDs, full Git SHAs and permanent HTTPS links without signed query parameters.

**Builds.** The client sends GET with `repositoryId`, `definitionId`, `branch` and `commit`. Return a JSON object in this form. Run links must use the configured pipeline web host.

```json
{
  "repositoryId": "web-app",
  "definitionId": 21,
  "runs": [{
    "id": 51, "branch": "topic/form", "commit": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "createdAtUtc": "2026-02-01T10:20:30Z", "status": "succeeded", "url": "https://ci.example/run/51"
  }]
}
```

Use `pending`, `running`, `succeeded`, `failed`, `canceled` or `timedOut`. Unknown outcomes block success. The monitor records links and statuses. The non-Azure adapters cannot enqueue, deploy, publish review comments or diagnose raw logs. A missing run or API error requires investigation.

**Assigned reviews.** Set repository `provider=json-feed` and `reviewApiUrl`. The client sends GET with `repositoryId`, `page`, `perPage=100` and one of `reviewer`, `pullRequestId` or `branch`. Send active assignments, the exact requested item or the branch history respectively. Use `open`, `merged` or `closed` for status. Return an empty list when there are no matches. Source and target must be fetchable from the configured Git remote. Report only same-repository branches through a generic feed. The monitor checks reviewer membership again before local analysis. The adapter can supply `comments` with `id`, `author`, `createdAtUtc`, `updatedAtUtc` and `body` on each review. GitLab uses the [merge request notes API](https://docs.gitlab.com/api/notes/).

```json
{
  "repositoryId": "web-app",
  "pullRequests": [{
    "id": 8, "title": "Check the form", "url": "https://git.example/team/app/pr/8",
    "reviewers": ["expert"], "author": "maker", "status": "open",
    "sourceBranch": "topic/form", "targetBranch": "main",
    "sourceCommit": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "targetCommit": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "createdAtUtc": "2026-02-01T10:20:30Z"
  }]
}
```

## Verify before enabling scheduled work

Run the offline adapter tests and then verify the approved endpoints separately. Compare the assigned review list with the user's web view. Confirm an existing run, branch and full SHA against the provider UI using read-only refresh. If access fails, check the host, variable name and permissions. Never queue a build or post a comment to test a connection. A passing fixture cannot establish live access.

Contracts for built-in integrations follow the [GitHub workflow runs API](https://docs.github.com/en/rest/actions/workflow-runs), [GitLab pipelines API](https://docs.gitlab.com/api/pipelines/) and [GitLab merge requests API](https://docs.gitlab.com/api/merge_requests/).
