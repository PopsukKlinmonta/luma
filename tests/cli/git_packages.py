"""Exercise the full install and restore workflow using local, throwaway Git repos."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile


def check(compiler, root):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=str(root / "gitconfig"), GIT_CONFIG_NOSYSTEM="1",
               GIT_TERMINAL_PROMPT="0")

    def run(cwd, *args, error=None, extra_env=None):
        run_env = env if extra_env is None else {**env, **extra_env}
        result = subprocess.run(args, cwd=cwd, env=run_env, timeout=25, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if error is None:
            assert result.returncode == 0, (args, result.stdout, result.returncode)
        else:
            assert result.returncode in (1, 2) and error in result.stdout, (args, result.stdout)
        return result.stdout.strip()

    def publish(directory):
        run(directory, "git", "add", ".")
        run(directory, "git", "-c", "user.name=Example", "-c", "user.email=dev@example.org",
            "commit", "-qm", "fixture")
        return run(directory, "git", "rev-parse", "HEAD")

    def create(directory):
        directory.mkdir()
        run(directory, "git", "init", "--quiet", "--object-format=sha1")

    leaf = root / "leaf"
    create(leaf)
    (leaf / "luma.toml").write_text('[package]\nname = "leaf"\n[lib]\nentry = "lib.lm"\n')
    (leaf / "lib.lm").write_text('export function value(): i64 { return 21; }\n')
    first = publish(leaf)
    (leaf / "lib.lm").write_text('export function value(): i64 { return 22; }\n')
    latest = publish(leaf)
    # Simulate a remote dependency without internet access or third-party code.
    url = "https://example.invalid/repo"
    run(root, "git", "config", "--global", f"url.{leaf.as_uri()}.insteadOf", url)
    repo = root / "git source"
    create(repo)
    parent = repo / "modules/twice"
    parent.mkdir(parents=True)
    (parent / "entry.lm").write_text('import { value } from "leaf";\n'
                                     'export function answer(): i64 { return 2 * value(); }\n')
    child = parent / "luma.toml"
    child.write_text('[package]\nname="twice"\n[lib]\nentry="entry.lm"\n[dependencies]\n'
                     f'leaf={{rev="{first}", git="{url}"}}\n')
    revision = publish(repo)
    run(root, compiler, "new", "app")
    app = root / "app"
    manifest = app / "luma.toml"
    source = app / "src/main.lm"
    source.write_text('import { answer } from "twice";\nprintln(answer());\n')
    lock = app / "luma.lock"
    install = [compiler, "install"]
    add = [*install, "--git", repo.as_uri(), "--rev", revision, "--subdir", "modules/twice"]
    original = manifest.read_bytes()
    run(app, *install, "--locked", error="luma.lock")
    run(app, *add, "--offline", error="offline")
    for rev in ("main", revision[:12], "x" * 40, revision + "0"):
        run(app, *install, "--git", repo.as_uri(), "--rev", rev, error="40 lowercase")
    for sub in ("..", ".git", "x//y", "a/../b", "a/", "/tmp", "x\\y", "C:/test"):
        run(app, *add[:-1], sub, error="--subdir")
    for urlarg in ("-q", "ftp://example.org", "https://user@example.org/x", 'https://host/abc"'):
        run(app, *install, "--git", urlarg, "--rev", revision, error="https://")
    assert not lock.exists() and manifest.read_bytes() == original
    run(app, *add[:-1], "missing", error="luma.toml")
    assert not lock.exists() and manifest.read_bytes() == original
    tmp = app / ".luma.lock.tmp"
    tmp.write_text("untouched")
    run(app, *add, error="cannot update luma.lock")
    assert tmp.read_text() == "untouched" and manifest.read_bytes() == original
    tmp.unlink()
    run(app, *add)
    pinned = manifest.read_bytes()
    locked = lock.read_bytes()
    assert b'git = "' in pinned and b'subdir = "modules/twice"' in pinned
    assert locked.count(b"[[package]]") == 2 and first.encode() in locked and revision.encode() in locked
    assert latest.encode() not in locked and not list(app.glob(".luma.*.tmp"))
    run(app, *add)
    assert pinned == manifest.read_bytes() and locked == lock.read_bytes()
    assert run(app, compiler, "run") == "42"
    assert run(root, compiler, "app/src/main.lm") == "42"
    run(app, *install, "--offline", "--locked")
    lock.write_bytes(locked.replace(first.encode(), latest.encode()))
    run(app, *install, "--locked", error="stale")
    run(app, *install, "--offline")
    assert lock.read_bytes() == locked
    manifest.write_bytes(pinned.replace(revision.encode(), first.encode()))
    run(app, *install, "--locked", error="stale")
    assert lock.read_bytes() == locked
    manifest.write_bytes(pinned)
    cache = app / ".luma"
    extra = cache / first / "extra.lm"
    extra.write_text("unexpected")
    run(app, *install, "--locked", "--offline", error="differs")
    assert extra.read_text() == "unexpected"
    extra.unlink()
    cached = cache / first / "lib.lm"
    cached.write_text("edited")
    run(app, *install, "--locked", "--offline", error="differs")
    assert cached.read_text() == "edited"
    cache.rename(root / "detached")
    run(app, compiler, "check", error="luma install")
    run(app, *install, "--locked", "--offline", error="offline")
    assert not cache.exists()
    run(app, *install, "--locked")
    assert run(app, compiler, "run", "--release") == "42"

    # A branch and annotated tag can have the same name and different commits.
    run(leaf, "git", "branch", "series/stable", first)
    run(leaf, "git", "-c", "user.name=Example", "-c", "user.email=dev@example.org",
        "tag", "-am", "release", "series/stable", latest)
    run(leaf, "git", "tag", "v1", first)
    run(root, compiler, "new", "consumer")
    consumer = root / "consumer"
    project = consumer / "luma.toml"
    pins = consumer / "luma.lock"
    empty = project.read_bytes()
    remote = [*install, "--git", url]
    branch = [*remote, "--branch", "series/stable"]
    tag = [*remote, "--tag", "series/stable"]
    for flags in (["--branch", ""], ["--branch", "../bad"], ["--tag", "-q"],
                  ["--tag", "a:b"], ["--tag", "v*"], ["--tag", "x", "--rev", first],
                  ["--branch", "a", "--tag", "b"], ["--tag", "a", "--tag", "b"],
                  ["--branch", "a", "--subdir", ".."], ["--branch", "a", "--locked"]):
        run(consumer, *remote, *flags, error="Usage")
    for spec in ("", "../leaf", "@1.0.0", "leaf@", "leaf@v1", "leaf@01.2.3", "leaf@0.1.*",
                 "leaf@1.2.3@x", "leaf@0.1.0/..", "A" * 128):
        run(consumer, *install, spec, error="Usage")
    run(consumer, *remote, "leaf", error="Usage")
    run(consumer, *install, "leaf", "extra", error="Usage")
    run(consumer, *install, "leaf", "--offline", error="offline")
    run(consumer, *branch, "--offline", error="offline")
    run(consumer, *tag, "--offline", error="offline")
    assert not (consumer / ".luma").exists()
    run(consumer, *remote, "--tag", "absent", error="cannot resolve")
    assert project.read_bytes() == empty and not pins.exists()
    run(consumer, *branch)
    assert first in pins.read_text() and "series/stable" not in project.read_text()
    old = pins.read_bytes()
    run(leaf, "git", "branch", "-f", "series/stable", latest)
    (consumer / ".luma").rename(root / "old-branch")
    run(consumer, *install, "--locked")
    run(consumer, *install)
    assert pins.read_bytes() == old and first in project.read_text()
    custom = project.read_bytes().rstrip() + b" # keep this comment\r\n"
    project.write_bytes(custom)
    run(consumer, *branch)
    assert pins.read_bytes() == old.replace(first.encode(), latest.encode())
    assert project.read_bytes() == custom.replace(first.encode(), latest.encode())
    run(consumer, *remote, "--tag", "v1")
    assert pins.read_bytes() == old
    run(consumer, *tag)
    assert latest in pins.read_text()
    run(consumer, *install, "--git", leaf.as_uri(), "--tag", "v1", error="already in use")
    assert latest in pins.read_text()
    run(consumer, *remote, "--rev", first)
    assert project.read_bytes() == custom
    run(consumer, *install, "--locked", "--offline")

    # A local catalog uses the same URL rewrite as a mirrored Git repository.
    catalog = root / "library"
    create(catalog)
    (catalog / "catalog").mkdir()
    index = catalog / "catalog/leaf.toml"
    public = "https://github.com/luma-lang/library.git"
    run(root, "git", "config", "--global", f"url.{catalog.as_uri()}.insteadOf", public)
    run(catalog, "git", "symbolic-ref", "HEAD", "refs/heads/main")
    versions = []
    for version in ("1.0.0", "1.1.0"):
        (leaf / "luma.toml").write_text(f'[package]\nname = "leaf"\nversion = "{version}"\n'
                                        '[lib]\nentry = "lib.lm"\n')
        versions.append(publish(leaf))
    one, two = versions
    rows = (f'# releases\r\nlatest = "1.1.0"\r\n'
            f'"1.0.0" = {{ git="{url}", rev="{one}" }}\r\n'
            f'"1.1.0" = {{ rev="{two}", git="{url}" }} # current')
    index.write_bytes(rows.encode())
    publish(catalog)
    guard = consumer / ".luma/resolve.lock"
    guard.write_text("other process")
    run(consumer, *install, "leaf", error="resolve.lock")
    assert guard.read_text() == "other process"
    guard.unlink()
    run(consumer, *install, "leaf")
    assert two in project.read_text() and two in pins.read_text()
    run(consumer, *install, "leaf@1.0.0")
    assert one in project.read_text() and one in pins.read_text()
    before = project.read_bytes(), pins.read_bytes()
    run(consumer, *install, "unknown", error="package not found")
    run(consumer, *install, "leaf@1.0.1", error="version not found")
    (catalog / "catalog/other.toml").write_text(rows)
    publish(catalog)
    run(consumer, *install, "other", error="differs from the catalog")
    for content, error in ((rows.replace(url, leaf.as_uri()), "invalid"),
                           (rows.replace(two, "bad"), "invalid"),
                           (rows.replace(two, one), "differs from the catalog"),
                           (rows + '\n"1.1.0" = {}', "invalid"),
                           (rows + "\x00", "invalid"),
                           (rows + "x" * 65536, "invalid")):
        index.write_bytes(content.encode())
        publish(catalog)
        run(consumer, *install, "leaf", error=error)
        assert (project.read_bytes(), pins.read_bytes()) == before
        assert not (consumer / ".luma/resolve.lock").exists()
    run(repo, "git", "tag", "v1", revision)
    run(consumer, *install, "--git", repo.as_uri(), "--tag", "v1", "--subdir", "modules/twice")
    assert revision in pins.read_text() and first in pins.read_text()
    # The second direct dependency can be refreshed without editing the first.
    run(consumer, *remote, "--rev", two)
    assert revision in pins.read_text() and two in pins.read_text() and first in pins.read_text()
    project.write_bytes(before[0])
    pins.write_bytes(before[1])
    catalog.rename(root / "no-catalog")
    (consumer / ".luma").rename(root / "no-cache")
    run(consumer, *install, "--locked")
    assert (project.read_bytes(), pins.read_bytes()) == before

    # Regression #160: ambient GIT_INDEX_FILE (as set in git pre-commit hooks)
    # must never be modified or overwritten by `luma install`.
    other_repo = root / "other_repo"
    create(other_repo)
    (other_repo / "tracked.txt").write_text("keep\n")
    publish(other_repo)
    other_index = other_repo / ".git/index"
    index_before = other_index.read_bytes()
    run(app, *install, "--locked", "--offline", extra_env={"GIT_INDEX_FILE": str(other_index)})
    assert other_index.read_bytes() == index_before, "ambient GIT_INDEX_FILE was modified (#160)"
    if os.name != "nt":
        run(root, compiler, "new", "hook_app")
        hook_app = root / "hook_app"
        (hook_app / ".gitignore").write_text(".luma/\n")
        (hook_app / "empty.txt").write_bytes(b"")
        run(hook_app, *install, "--git", leaf.as_uri(), "--rev", first)
        run(hook_app, "git", "init", "--quiet", "--object-format=sha1")
        publish(hook_app)
        hook = hook_app / ".git/hooks/pre-commit"
        hook.write_text(f"#!/bin/sh\nexec {shlex.quote(compiler)} install --locked --offline\n")
        hook.chmod(0o755)
        (hook_app / "src/main.lm").write_text("println(1);\n")
        run(hook_app, "git", "-c", "user.name=Example", "-c", "user.email=dev@example.org",
            "commit", "-qam", "two")
        head_files = set(run(hook_app, "git", "ls-tree", "-r", "--name-only", "HEAD").splitlines())
        assert {"luma.toml", "luma.lock", "src/main.lm", "empty.txt"}.issubset(head_files), head_files

    # Regression #165: `luma install` (locked restore, --branch, --tag) must succeed
    # even when the caller environment sets GIT_DEFAULT_REF_FORMAT=reftable.
    reftable_env = {"GIT_DEFAULT_REF_FORMAT": "reftable"}
    (app / ".luma").rename(root / "cache-before-reftable")
    run(app, *install, "--locked", extra_env=reftable_env)
    assert run(app, compiler, "run") == "42"
    run(root, compiler, "new", "reftable_app")
    reftable_app = root / "reftable_app"
    run(reftable_app, *install, "--git", url, "--branch", "series/stable", extra_env=reftable_env)
    run(reftable_app, *install, "--git", url, "--tag", "v1", extra_env=reftable_env)
    assert first in (reftable_app / "luma.lock").read_text()

    shutil.move(leaf, root / "leaf.old")
    run(app, *install, "--locked", "--offline")
    run(app, *install, "--git", repo.as_uri(), "--rev", "0" * 40, error="cannot fetch")
    assert manifest.read_bytes() == pinned and lock.read_bytes() == locked
    child.write_text('[package]\nname="bad"\n[lib]\nentry="entry.lm"\n[dependencies]\n'
                     'foo = { path = "../../other" }\n')
    bad = publish(repo)
    run(app, *install, "--git", repo.as_uri(), "--rev", bad,
        "--subdir", "modules/twice", error="pinned HTTPS")
    assert manifest.read_bytes() == pinned and lock.read_bytes() == locked
    manifest.write_bytes(pinned + b'local = { path = "../leaf.old" }\n')
    run(app, *install, "--locked", error="editable path")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="luma_git_") as tmp:
        check(str(Path(sys.argv[1]).resolve()), Path(tmp).resolve())
