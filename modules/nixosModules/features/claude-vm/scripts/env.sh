# Load the project's direnv environment for Claude's Bash calls. The first load may download or
# build for a long time, so it goes on in the background once the hook has waited long enough.
dir=${XDG_RUNTIME_DIR:-/tmp}/claude-env
mkdir -p "$dir"
id=$(printf '%s' "$PWD" | sha256sum)
env=$dir/${id:0:16}

# Read at every call, so the environment shows up as soon as it is ready.
printf 'if [ -r %q ]; then . %q; fi\n' "$env" "$env" > "$CLAUDE_ENV_FILE"

# shellcheck disable=SC2016
setsid flock --nonblock "$env.lock" bash -c '
  direnv export bash > "$1.new" && mv "$1.new" "$1"
' _ "$env" </dev/null >"$env.log" 2>&1 &

if ! timeout 15 tail --pid=$! -f /dev/null; then
  echo "The project environment is still being built in the background, so its tools are missing for now. They appear by themselves when it is done. Log: $env.log"
fi
