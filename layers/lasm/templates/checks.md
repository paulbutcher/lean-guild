@@ volume
        - {{NPM_CACHE_VOLUME}}:/var/cache/npm

@@ npm
      # npm's cache, kept between jobs in its own volume. npm ci checks every
      # package against package-lock.json's integrity hashes, and the cache is
      # content-addressed and written atomically, so jobs share it safely, at
      # once too. A cached package is taken without asking the registry
      # again; a stalled download fails after a minute and is retried, rather
      # than holding the job for npm's default of five minutes a try.
      npm_config_cache: /var/cache/npm
      npm_config_prefer_offline: "true"
      npm_config_fetch_timeout: "60000"
      npm_config_fetch_retries: "5"
      npm_config_update_notifier: "false"

@@ install

      # Lasm and browser tests run where an npm project pins them: the test
      # subproject (test/package-lock.json) or an application's app/
      # (app/package-lock.json). Its packages may come from Lake's (file:
      # paths into .lake/packages), so this runs after the build.
      - name: Install Lasm
        if: env.SUPERSEDED != '1'
        run: |
          found=
          for d in test app; do
            if [ -f "$d/package-lock.json" ]; then
              (cd "$d" && npm ci --no-fund --no-audit)
              found=1
            fi
          done
          [ -n "$found" ] || echo "No test/ or app/ package-lock.json; Lasm tests are skipped."

@@ require
          # Fail, rather than skip with a warning, if Lasm is pinned but missing.
          if [ -f test/package-lock.json ] || [ -f app/package-lock.json ]; then export {{REQUIRE_LASM}}=1; fi

@@ site

      # A site's release tags are deployed to GitHub Pages by
      # .github/workflows/pages.yml, which runs scripts/build-site.sh: build
      # it here first, so a broken site never reaches a tag.
      - name: Site builds
        run: |
          if [ -f scripts/build-site.sh ]; then
            bash scripts/build-site.sh
            if [ ! -f _site/index.html ]; then
              echo "::error::scripts/build-site.sh left no _site/index.html"
              exit 1
            fi
          else
            echo "No scripts/build-site.sh; not a site."
          fi

@@ macos

  # Whether the macos job runs, on Linux so that the Mac's one runner isn't queued for nothing:
  # only in a repository with a GPU suite, which test/gpu-paths marks; then for a pull request
  # that changes a path it lists, and for a push to main unless its commit passed the macos job
  # as a pull request's head. Skipped where no runner serves the deployment (MACOS_RUNNER).
  gpu:
    if: vars.MACOS_RUNNER == 'on'
    runs-on: docker
    container:
      image: {{CI_IMAGE}}
    env:
      TOKEN: ${{ secrets.DEPS_READ_TOKEN }}
    outputs:
      run: ${{ steps.decide.outputs.run }}
    steps:
      - name: Whether it touches the GPU suite
        id: decide
        run: |
          api() { curl -fsS -u "ci-reader:$TOKEN" "$FORGE_URL/api/v1/repos/$GITHUB_REPOSITORY/$1"; }
          # What the forge can't say, it runs: a GPU suite skipped by mistake would pass unseen.
          run=false
          code="$(curl -sS -o gpu-paths -w '%{http_code}' -u "ci-reader:$TOKEN" \
            "$FORGE_URL/api/v1/repos/$GITHUB_REPOSITORY/raw/test/gpu-paths?ref=$GITHUB_SHA" || true)"
          paths="$(cat gpu-paths 2>/dev/null || true)"
          if [ "$code" = 404 ]; then
            echo "No test/gpu-paths: this repository has no GPU suite."
          elif [ "$code" != 200 ]; then
            echo "The forge didn't give test/gpu-paths ($code), so it runs."; run=true
          elif [ "$GITHUB_EVENT_NAME" = pull_request ]; then
            # What it changes since its base, from git: CI's token reads code, not pull requests.
            # Without file contents, since only the paths matter.
            git config --global "http.${FORGE_URL}/.extraHeader" \
              "Authorization: Basic $(printf 'ci-reader:%s' "$TOKEN" | base64 | tr -d '\n')"
            git init -q gate
            if git -C gate fetch -q --filter=blob:none "${FORGE_URL}/${GITHUB_REPOSITORY}.git" \
                  "+${GITHUB_REF}:refs/ci/head" "+refs/heads/${GITHUB_BASE_REF:-main}:refs/ci/base" \
                && files="$(git -C gate diff --no-renames --name-only "$(git -C gate merge-base refs/ci/base refs/ci/head)" refs/ci/head)"; then
              # Each line is a shell pattern for a whole path, its * crossing directories.
              while IFS= read -r f; do
                while IFS= read -r p; do
                  case "$p" in ''|'#'*) continue ;; esac
                  if [[ "$f" == $p ]]; then echo "$f matches $p."; run=true; fi
                done <<<"$paths"
              done <<<"$files"
              $run || echo "It changes nothing test/gpu-paths lists."
            else
              echo "git didn't say what it changes, so it runs."; run=true
            fi
          elif api "commits/$GITHUB_SHA/statuses?limit=50" |
              jq -e '[.[] | select(.context | endswith("/ macos (pull_request)"))] | max_by(.id) | .status == "success"' >/dev/null 2>&1; then
            echo "Its commit already passed the macos job as a pull request's head."
          else
            run=true
          fi
          echo "run=$run" >> "$GITHUB_OUTPUT"
          echo "The GPU suite $($run && echo runs || echo "doesn't run")."

  # The GPU suite, in Safari, WebKit and Chrome on the Mac's GPU: a Tart VM on the host, made for
  # one job and then thrown away. The test driver runs only that suite when GUILD_GPU=1.
  macos:
    needs: gpu
    if: needs.gpu.outputs.run == 'true'
    runs-on: macos
    env:
      TOKEN: ${{ secrets.DEPS_READ_TOKEN }}
      GH_OWNERS: ${{ vars.DEPS_GITHUB_OWNERS }}
      DEPS_REPOSITORIES: ${{ vars.DEPS_REPOSITORIES }}
      GUILD_BROWSERS: safari webkit chromium
    steps:
      # A commit that is no longer what it tests, main's head for a push or its pull request's head,
      # passes at once, here and before each step, and its GPU suite stops: the newer commit's own
      # run covers it, and the Mac serves every repository's jobs one at a time.
      - name: Still what it tests
        run: |
          cat > "$HOME/current.sh" <<'SCRIPT'
          branch=main
          [ "$GITHUB_EVENT_NAME" = pull_request ] && branch="$GITHUB_HEAD_REF"
          head="$(curl -fsS -u "ci-reader:$TOKEN" "$FORGE_URL/api/v1/repos/$GITHUB_REPOSITORY/branches/$branch" 2>/dev/null |
            grep -o '"commit":{"id":"[0-9a-f]*"' | head -1 | sed 's/.*"id":"//; s/"//')"
          if [ -n "$head" ] && [ "$head" != "$GITHUB_SHA" ]; then
            echo "$branch has moved on to $head, whose own run covers this commit."
            echo "SUPERSEDED=1" >> "$GITHUB_ENV"
            exit 1
          fi
          SCRIPT
          bash "$HOME/current.sh" || true

      - name: Check out
        if: env.SUPERSEDED != '1'
        run: |
          bash "$HOME/current.sh" || exit 0
          echo "$HOME/.elan/bin" >> "$GITHUB_PATH"
{{>checkout}}

      - name: Build
        if: env.SUPERSEDED != '1'
        run: |
          bash "$HOME/current.sh" || exit 0
          lake build
{{>lasm:install}}

      - name: GPU tests
        if: env.SUPERSEDED != '1'
        run: |
          bash "$HOME/current.sh" || exit 0
          export {{REQUIRE_LASM}}=1 GUILD_GPU=1
          # The suite and everything it started: Node, the browsers, safaridriver.
          stop() { local p; for p in $(pgrep -P "$1"); do stop "$p"; done; kill "$1" 2>/dev/null || true; }
          lake test &
          tests=$!
          while kill -0 "$tests" 2>/dev/null; do
            for _ in $(seq 30); do kill -0 "$tests" 2>/dev/null || break; sleep 1; done
            kill -0 "$tests" 2>/dev/null || break
            if ! bash "$HOME/current.sh"; then
              echo "Stopping the GPU suite."
              stop "$tests"
              exit 0
            fi
          done
          wait "$tests"
