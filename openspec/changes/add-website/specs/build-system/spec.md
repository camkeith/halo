# Spec Delta: build-system

## Purpose

Adds the generated web tokens, the Astro website project and its dependency policy, the website make targets, the site check, the Content Security Policy file, the AWS hosting infrastructure, the deploy target and the website CI workflow. (Replanned 2026-12-04, design.md D28: the Python site generator, the site checks inside `make lint` and the GitHub Pages workflow of the first plan are superseded.)

## ADDED Requirements

### Requirement: Generated web tokens
`Scripts/gen-design.py` SHALL also write `website/src/styles/tokens.css` from `Design/System/tokens.json`: colors with light values in `:root`, dark values under `prefers-color-scheme: dark` and in a `.lydite` scope, High Contrast values under `prefers-contrast: more`, and the motion, spacing, radius, type, shadow and size values the site uses. `--check` SHALL report the file when it is out of date, so `make lint` fails.

#### Scenario: Token change
- **WHEN** a color value in `tokens.json` changes and `make design` has not run
- **THEN** `make lint` prints `out of date: website/src/styles/tokens.css (run make design)` and exits 1

#### Scenario: Regeneration is stable
- **WHEN** `make design` runs twice in a row
- **THEN** the second run writes nothing and `gen-design.py --check` exits 0

### Requirement: Astro website project
`website/` SHALL be an Astro project with static output, React islands and TypeScript in strict mode. Every page SHALL be prerendered HTML. `astro check` SHALL report no errors, warnings or hints. Astro telemetry SHALL be disabled by `ASTRO_TELEMETRY_DISABLED=1` in every make target and CI step, and the targets SHALL run the locally installed `astro` binary, never `npx`.

#### Scenario: Static output
- **WHEN** `make site-build` runs
- **THEN** `website/dist/` contains `index.html`, `privacy/index.html`, `terms/index.html` and `404.html`, and no server or adapter output

#### Scenario: No telemetry
- **WHEN** the Makefile and `.github/workflows/website.yml` are read
- **THEN** every step that runs `astro` sets `ASTRO_TELEMETRY_DISABLED=1`

### Requirement: Dependency policy
Every npm dependency SHALL be pinned to an exact version that was published at least 7 days before it was pinned, with `website/package-lock.json` committed and `website/.npmrc` setting `engine-strict=true`, `ignore-scripts=true` and `save-exact=true`. The Node version SHALL be pinned in `website/.nvmrc` and bounded in `package.json` `engines`. Each dependency's version, publish date and license SHALL be recorded in design.md, and no GPL or AGPL package SHALL appear in the lock.

#### Scenario: Exact pins
- **WHEN** `website/package.json` is read
- **THEN** every dependency version is an exact version with no `^`, `~`, range or tag, and each matches design.md D30

#### Scenario: Install scripts stay off
- **WHEN** `npm ci` runs in `website/`
- **THEN** no package install script runs and `astro build` still succeeds

### Requirement: Website make targets
`make site` SHALL run the Astro dev server bound to 127.0.0.1 on port 8787. `make site-build` SHALL run `npm ci` and `astro build` into `website/dist/` (gitignored). `make site-preview` SHALL serve the built site with `astro preview` on 127.0.0.1:8787 with the production Content Security Policy header. `make infra-check` SHALL run `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` in `infra/website/` with the pinned Terraform.

#### Scenario: Local only
- **WHEN** `make site` or `make site-preview` is running
- **THEN** `http://127.0.0.1:8787/` returns the page and the server listens on no address other than 127.0.0.1

#### Scenario: Pinned Terraform
- **WHEN** `make infra-check` runs on the dev Mac without a `TERRAFORM` override
- **THEN** it installs Terraform 1.17.2 into `.tools/` after checking the archive's SHA-256, and fails if the checksum differs

### Requirement: One site URL
The site's absolute origin SHALL be set in one place, the Makefile's `SITE_URL` (default `http://127.0.0.1:8787/`), passed to `astro build` and `site-check.py`; `astro.config.mjs` SHALL fail when `SITE_URL` is missing. The repository SHALL contain no AWS account id, bucket name or distribution domain.

#### Scenario: Deploy origin
- **WHEN** `make site-deploy` builds the site
- **THEN** every canonical, `og:url` and `og:image` URL in `website/dist/` starts with `https://<distribution_domain>/` from `terraform output`

### Requirement: make site-check
`make site-check` SHALL run `gen-design.py --check`, `make site-build`, `astro check` and `Scripts/site-check.py` (Python standard library, 3.9 compatible, run with `/usr/bin/python3 -I`), running every step even after one fails and failing if any did. `site-check.py` SHALL print one `FAIL site-check:` line per problem and exit 1, or print `ok site-check`, applying the rules in the following requirements and design.md D36, and SHALL print the per-page byte totals and the JavaScript total.

#### Scenario: Clean site
- **WHEN** `make site-check` runs on the finished site
- **THEN** it prints `ok site-check` and exits 0

### Requirement: Site check for URLs and requests
`site-check.py` SHALL fail on an absolute `http(s)` URL other than the repository, the `SITE_URL` canonical and Open Graph URLs and SVG namespaces, in the built HTML, CSS and SVG and in the website sources, the legal Markdown, the infrastructure files and the workflow; on a resource reference in the built site that is not same-origin; and on a network, cookie or storage API in Halo's own website code.

#### Scenario: Third-party font
- **WHEN** `website/src/styles/site.css` gains `@import url(https://fonts.googleapis.com/css2?family=Archivo)`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

### Requirement: Site check for accessibility and links
`site-check.py` SHALL fail on an `img` without `alt`, a visible `svg` without an accessible name, a focusable element inside an `aria-hidden` element, and a broken link, asset or fragment in the built site.

#### Scenario: Broken link
- **WHEN** a page links to `/missing/`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that link and exits 1

#### Scenario: Off-site link without a new tab
- **WHEN** a built link to `https://github.com/camkeith/halo` lacks `target="_blank"`, or a link to `/privacy/` has a `target`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming the file and the link and exits 1

### Requirement: Font and brand files ship intact
The font license files in `website/public/fonts/` and the brand SVGs in `website/public/brand/` SHALL be byte-identical to their sources in `Packages/HaloUI` and `Design/Brand`; the license files SHALL be exempt from the content rules only while they are identical.

#### Scenario: Font licenses ship intact
- **WHEN** `make site-check` runs on the finished site, whose `OFL-*.txt` files contain the license's own absolute URLs
- **THEN** it does not fail on those URLs, and it fails if either license file differs from its `HaloUI` source

### Requirement: Site check for content
`site-check.py` SHALL fail on an em dash; a literal color in the website sources outside `tokens.css`, a `style` attribute in the built HTML, or `theme-color` values that differ from `ground`; "open source" in any checked file (built from parts so the check never matches its own source) or a listed competitor name on the built features or 404 page; a stray availability string; a hallmark whose text disagrees with its `data-latency-ms`; or missing page metadata.

#### Scenario: Literal color
- **WHEN** `website/src/styles/site.css` gains `color: #ffffff`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming that file and line, and exits 1

### Requirement: Site check for budgets
`site-check.py` SHALL fail on a page over its byte budget, on more than 110 KB of gzip-compressed JavaScript on the features page, on any JavaScript on the other pages, and on a source map in the built site.

#### Scenario: Script on a legal page
- **WHEN** the legal page layout gains a client script
- **THEN** `make site-check` reports JavaScript on `privacy/index.html` and `terms/index.html` and exits 1

#### Scenario: Over the JavaScript budget
- **WHEN** the features page's scripts exceed 110 KB gzip-compressed
- **THEN** `make site-check` reports the measured total and the budget and exits 1

### Requirement: Content Security Policy file
`infra/website/content-security-policy.txt` SHALL be the only source of the site's Content Security Policy, read by Terraform and by `astro preview`. It SHALL allow only `'self'` and the `sha256-` hashes of the inline scripts and styles the build emits, with `frame-ancestors 'none'`, and SHALL NOT contain `'unsafe-inline'`, `'unsafe-eval'`, a wildcard, a scheme source or a host.

#### Scenario: Unsafe keyword
- **WHEN** `'unsafe-inline'` is added to the file
- **THEN** `make site-check` reports it and exits 1

### Requirement: Site check for CSP hashes
`site-check.py` SHALL fail when an inline script or style in the built site has no hash in `content-security-policy.txt`, or when the file holds a hash that no built page uses.

#### Scenario: Astro runtime changes
- **WHEN** a dependency upgrade changes the inline island runtime Astro emits
- **THEN** `make site-check` names the inline script and its missing hash and exits 1 until the file is updated

### Requirement: Private S3 origin
`infra/website/` SHALL define, with Terraform and the `hashicorp/aws` provider pinned to exact versions in `us-east-1`, a private S3 bucket (all public access blocked, bucket owner enforced, SSE-S3, versioning on) whose policy lets only one CloudFront distribution read objects, through Origin Access Control. State SHALL be local and gitignored, `.terraform.lock.hcl` SHALL be committed, and the outputs SHALL be the bucket name, the distribution id and the distribution domain.

#### Scenario: Validate
- **WHEN** `make infra-check` runs
- **THEN** `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` succeed with no credentials

#### Scenario: Bucket access
- **WHEN** the bucket policy is read
- **THEN** it allows only `s3:GetObject` to the CloudFront service principal on the condition that the source ARN is this distribution

### Requirement: CloudFront distribution
The distribution SHALL redirect HTTP to HTTPS, serve HTTP/2 and HTTP/3, use `PriceClass_100` and compression, use `index.html` as the default root object, map directory paths to `index.html` with a CloudFront Function, and answer 403 and 404 errors with `/404.html` and status 404.

#### Scenario: Distribution settings
- **WHEN** `infra/website/main.tf` is read
- **THEN** the distribution has `redirect-to-https`, `http2and3`, `PriceClass_100`, `compress = true`, `default_root_object = "index.html"`, the viewer-request function and both error responses

### Requirement: Security headers
A CloudFront response headers policy SHALL send HSTS, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, a `Permissions-Policy` denying camera, microphone and geolocation, and the Content Security Policy from `content-security-policy.txt`.

#### Scenario: Headers policy
- **WHEN** the response headers policy in `infra/website/main.tf` is read
- **THEN** it sets each of those headers with override on, and its CSP comes from the file

### Requirement: No access logs
The website infrastructure SHALL configure no access logging of any kind: no S3 server access logs, no CloudFront standard or real-time logs, and no CloudFront Function log output.

#### Scenario: No logs
- **WHEN** `infra/website/*.tf` is searched for `logging_config`, `aws_s3_bucket_logging`, `realtime_log_config`, `aws_cloudwatch_log_delivery` and `target_bucket`, and `infra/website/*.tf` and `infra/website/functions/*.js` are searched for `console.log`
- **THEN** there is no match, and `make site-check` fails if one is added

### Requirement: Deploy guards
`make site-deploy` SHALL refuse to run when `git status --porcelain` prints anything or when a Terraform output is missing or empty, before building or contacting AWS.

#### Scenario: Dirty tree
- **WHEN** `make site-deploy` runs with an uncommitted change
- **THEN** it prints why it refused and exits 1 before building or contacting AWS

#### Scenario: Not applied
- **WHEN** `make site-deploy` runs before `terraform apply` has created the outputs
- **THEN** it names the missing output and exits 1 before building

### Requirement: Deploy uploads and caching
`make site-deploy` SHALL build with `SITE_URL` from the distribution domain, upload `/_astro/` with `Cache-Control: public,max-age=31536000,immutable`, upload every other file with `Cache-Control: no-cache` while deleting files no longer built, invalidate `/*`, and then prune stale hashed files.

#### Scenario: Upload order
- **WHEN** `make site-deploy` runs with stub `aws` and `terraform` commands that log their arguments
- **THEN** the log shows the `_astro/` upload, the main upload with deletion, the invalidation of `/*` and the prune, in that order

### Requirement: AWS writes by the lead only
Only the lead SHALL run `make site-deploy` and `terraform apply`; agents and CI SHALL NOT run `terraform apply`, `terraform plan` against real credentials or any AWS write.

#### Scenario: CI holds no credentials
- **WHEN** `.github/workflows/website.yml` is read
- **THEN** no step references a secret, AWS credentials or a deploy

### Requirement: Website CI triggers and permissions
`.github/workflows/website.yml` SHALL run on pull requests that change `website/**`, `infra/website/**`, `docs/legal/**`, `Design/System/tokens.json`, `Design/Brand/**` (the brand copies and the live mark geometry), `Scripts/gen-design.py`, `Scripts/site-check.py`, `Scripts/site-deploy.sh`, the `Makefile` or the workflow itself, on `ubuntu-latest` with only `contents: read` and a `timeout-minutes` limit, and SHALL NOT deploy.

#### Scenario: Unrelated pull request
- **WHEN** a pull request changes only `App/`
- **THEN** the website workflow does not run

### Requirement: Website CI steps
The website workflow SHALL pin every action by full commit SHA with the version in a comment, check out without persisted credentials, install Node from `website/.nvmrc`, run `make site-check`, install the pinned Terraform with a SHA-pinned action and run `make infra-check`.

#### Scenario: Least privilege
- **WHEN** the workflow file is read
- **THEN** its only permission is `contents: read`, every `uses:` line has a 40-character SHA and a version comment, and its `run` steps are `make site-check` and `make infra-check`

### Requirement: Documentation of the site
README.md SHALL have a Website section naming `make site`, `make site-check` and `make site-deploy` and saying the address is the CloudFront URL printed by `terraform output` until a domain exists. CLAUDE.md SHALL list `website/` and `infra/website/` in the layout, the website make targets, and a website rules paragraph with the AWS deploy rule and the no-logs promise. `make docs-check` SHALL pass.

#### Scenario: Docs guard
- **WHEN** `make docs-check` runs after the docs are updated
- **THEN** it prints `ok docs-check`

### Requirement: Design and synthesis records
DESIGN.md SHALL describe the self-hosted web fonts, and the synthesis section 10 SHALL have a row for `add-website` describing the Astro site and the AWS hosting.

#### Scenario: Synthesis row
- **WHEN** synthesis section 10 is read
- **THEN** it has a row 2b for `add-website` with the same five columns as its neighbors
