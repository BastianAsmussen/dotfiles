# Replace the commits the user confirmed with their signed versions. Reads a bundle on stdin.
old=$1
new=$2
branch=$3

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT
cat > "$bundle"

git fetch --quiet --no-tags "$bundle" refs/confirmed
git update-ref "refs/remotes/origin/$branch" "$new"

if jj root >/dev/null 2>&1; then
  jj git import --quiet
  jj rebase --quiet -s "children($old) ~ ::$new" -d "$new"
  jj bookmark set --quiet --allow-backwards "$branch" -r "$new"
  jj abandon --quiet "$new..$old"
elif [ "$(git rev-parse HEAD)" = "$old" ]; then
  # Both commits have the same tree, so the index and the files stay as they are.
  git update-ref -m "claude-vm: confirmed" HEAD "$new" "$old"
elif git merge-base --is-ancestor "$old" HEAD; then
  git rebase --quiet --autostash --onto "$new" "$old"
else
  echo "Pushed to $branch, but HEAD has moved elsewhere, so the workspace was left alone." >&2
  exit 1
fi

echo "Pushed to $branch and synced the workspace."
