"""Review, sign and push the commits that Claude left in a shared repository.

The guest can write to the repository, so its configuration and hooks are never
trusted: the commits are fetched into a repository of the host's own, and only
that one is used to show, sign and push them.

Prints `<old> <new> <branch>` and writes a bundle for the guest to catch up with.
"""

import hashlib
import os
import re
import subprocess
import sys
from pathlib import Path

REMOTE_URL = re.compile(r"(https://|ssh://)[A-Za-z0-9][^\s]*|[A-Za-z0-9._]+@[A-Za-z0-9][^\s:]*:[^\s]+")


def fail(message):
    sys.exit(f"claude-vm confirm: {message}")


def run(*args, data=None, check=True):
    result = subprocess.run(args, input=data, stdout=subprocess.PIPE)
    if check and result.returncode != 0:
        fail(f"`{args[0]} {args[1]}` failed")
    return result.stdout if result.returncode == 0 else b""


def strip_signature(raw, parents):
    """Return the headers and body of a commit, unsigned and with its parents replaced."""
    header, _, body = raw.partition(b"\n\n")
    kept = []
    dropping = False
    for line in header.split(b"\n"):
        if line.startswith(b" "):
            if not dropping:
                kept.append(line)
            continue
        dropping = line.startswith((b"gpgsig ", b"gpgsig-sha256 "))
        if dropping:
            continue
        if line.startswith(b"parent "):
            parent = line[7:].decode()
            line = b"parent " + parents.get(parent, parent).encode()
        kept.append(line)
    return b"\n".join(kept), body


def main():
    bundle, *rest = sys.argv[1:]
    here = Path.cwd()
    top = next((d for d in (here, *here.parents) if (d / ".git").exists()), None)
    if top is None:
        fail("not in a Git repository")

    shared = ("git", "-C", str(top))
    common = run(*shared, "rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip()
    url = run("git", "config", "--file", f"{common}/config", "remote.origin.url", check=False).decode().strip()
    if not REMOTE_URL.fullmatch(url):
        fail(f"unsupported origin: {url!r}")

    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    clean = cache / "claude-vm" / f"{hashlib.sha256(url.encode()).hexdigest()[:16]}.git"
    if not clean.exists():
        run("git", "init", "--quiet", "--bare", str(clean))

    def git(*args, **kwargs):
        return run("git", f"--git-dir={clean}", *args, **kwargs)

    if rest:
        branch = rest[0]
    else:
        branch = run(*shared, "symbolic-ref", "--quiet", "--short", "HEAD", check=False).decode().strip()
    if not branch:
        # jj leaves HEAD detached, so fall back to the default branch.
        head = git("ls-remote", "--symref", url, "HEAD").decode()
        match = re.match(r"ref: refs/heads/(\S+)\tHEAD", head)
        branch = match[1] if match else fail("name the branch to push to")
    git("check-ref-format", f"refs/heads/{branch}")

    git("fetch", "--quiet", "--no-tags", str(top), "+HEAD:refs/incoming")
    git("fetch", "--quiet", "--no-tags", "--prune", url, "+refs/heads/*:refs/remote/*")
    old = git("rev-parse", "refs/incoming").decode().strip()
    pending = git("rev-list", "--reverse", "--topo-order", old, "--not", "--glob=refs/remote/*").decode().split()
    if not pending:
        fail("nothing to confirm")

    base = git("rev-parse", "--quiet", "--verify", f"refs/remote/{branch}", check=False).decode().strip()
    if base and git("merge-base", base, old, check=False).decode().strip() != base:
        fail(f"{branch} has moved on the remote; have Claude rebase first")

    show = ("git", f"--git-dir={clean}", "log", "--reverse", "--stat", "--patch", "--no-ext-diff", "--no-textconv")
    subprocess.run((*show, old, "--not", "--glob=refs/remote/*"), stdout=sys.stderr)
    subprocess.run(
        ("git", f"--git-dir={clean}", "--no-pager", "log", "--oneline", old, "--not", "--glob=refs/remote/*"),
        stdout=sys.stderr,
    )
    print(f"\nSign {len(pending)} commit(s) and push to {branch} at {url}? [y/N] ", end="", file=sys.stderr, flush=True)
    if sys.stdin.readline().strip().lower() not in ("y", "yes"):
        fail("nothing was signed or pushed")

    key = git("config", "user.signingkey").decode().strip()
    gpg = git("config", "gpg.program", check=False).decode().strip() or "gpg"
    signed = {}
    boundary = set()
    for commit in pending:
        raw = git("cat-file", "commit", commit)
        header, body = strip_signature(raw, signed)
        boundary.update(p for p in re.findall(r"^parent (\w+)$", raw.partition(b"\n\n")[0].decode("latin-1"), re.M) if p not in signed)
        signature = run(gpg, "--detach-sign", "--armor", "--local-user", key, data=header + b"\n\n" + body)
        header += b"\ngpgsig " + signature.strip().replace(b"\n", b"\n ")
        signed[commit] = git("hash-object", "-t", "commit", "-w", "--stdin", data=header + b"\n\n" + body).decode().strip()

    new = signed[old]
    git("update-ref", "refs/confirmed", new)
    git("bundle", "create", "--quiet", bundle, "refs/confirmed", *(f"^{p}" for p in boundary))
    git("push", url, f"{new}:refs/heads/{branch}")
    print(old, new, branch)


main()
