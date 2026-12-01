#!/bin/bash
# Copyright (c) 2026 Paul Butcher. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

# Run inside a clone of the macOS image, at login: waits for the host to hand over the runner's
# secret and configuration, runs one macos job, and shuts the VM down, so that the host throws
# it away and the next job starts in a fresh clone.
cd "$HOME/runner" || exit 1
until [ -s config.yml ] && [ -s secret ]; do sleep 2; done
# The host's toolchains, which macOS mounts a moment after login.
for _ in $(seq 60); do [ -d "$HOME/.elan/toolchains/" ] && break; sleep 2; done
if [ ! -d "$HOME/.elan/toolchains/" ]; then
  echo "guild: the shared toolchains folder isn't mounted, so this job downloads its toolchain into the VM" >> job.log
  rm -f "$HOME/.elan/toolchains" && mkdir "$HOME/.elan/toolchains"
fi
# Lines starting `guild:` are this script's own, which the host shows as the job goes.
{
  echo "guild: registering with the forge"
  if forgejo-runner create-runner-file -c config.yml --instance http://localhost:3000 \
      --secret "$(tr -d '[:space:]' < secret)" --name macos; then
    rm -f secret
    echo "guild: registered; waiting for a macos job"
    forgejo-runner one-job --wait -c config.yml
    echo "guild: the runner ended (exit $?)"
  else
    echo "guild: registering failed (exit $?)"
  fi
} >> job.log 2>&1
sudo shutdown -h now
