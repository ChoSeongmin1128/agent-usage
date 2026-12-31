#!/usr/bin/env python3
"""AgentUsage를 빌드하고 서명, 공증, 게시한다.

    Scripts/release.py staging --candidate 1                 시험판을 만들어 확인하고 멈춤
    Scripts/release.py staging --candidate 1 --publish       GitHub Release와 업데이트 피드에 게시
    Scripts/release.py prod --from v1.0.0-stg.1 --publish    확인한 시험판과 같은 코드를 운영으로 게시
    Scripts/release.py prod --from v1.0.0-stg.1 --publish --tap ../homebrew-tap

버전과 빌드 번호는 Xcode 프로젝트에, 변경 사항은 docs/release-notes/<버전>.md에 적어 커밋한다.
게시한 태그와 파일은 바꾸지 않는다. 고칠 것이 있으면 다음 후보나 다음 버전을 만든다.
Release를 올린 뒤 피드를 올리기 전에 끊겼으면 같은 명령을 다시 실행한다. 이미 올린 파일로 이어서 한다.
"""

import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parent.parent
REPOSITORY = "ChoSeongmin1128/agent-usage"
GITHUB_ACCOUNT = "ChoSeongmin1128"
PAGES = "https://choseongmin1128.github.io/agent-usage"
TEAM = "5YG4V2PLZV"
CERTIFICATE = "A4F7A686CAD1108C148DA7C53E707F308304480F"
NOTARY_PROFILE = "ClaudeUsageNotary"
# 업데이트에 서명하는 키의 키체인 계정. 적지 않으면 sign_update가 다른 앱의 키(기본값 ed25519)를 쓴다.
UPDATE_KEY_ACCOUNT = "AgentUsageUpdates"
MINIMUM_SYSTEM = "26.0"
DMG_NAME = "AgentUsage.dmg"
CHANNELS = {
    "staging": {"name": "AgentUsage-stg", "id": "com.seongmin.AgentUsage.staging", "feed": "channels/staging/appcast.xml"},
    "prod": {"name": "AgentUsage", "id": "com.seongmin.AgentUsage", "feed": "appcast.xml"},
}


class Stop(Exception):
    pass


def run(*command, quiet=True, **options):
    """실패하면 출력의 끝을 보여 주고 멈춘다."""
    result = subprocess.run([str(part) for part in command], capture_output=quiet, text=True, **options)
    if result.returncode:
        detail = "\n".join(((result.stdout or "") + (result.stderr or "")).strip().splitlines()[-25:])
        raise Stop(f"{Path(str(command[0])).name} {command[1] if len(command) > 1 else ''} 실패({result.returncode})\n{detail}")
    return result.stdout or ""


def git(*arguments):
    return run("git", "-C", ROOT, *arguments).strip()


def github(*arguments, **options):
    """활성 계정을 바꾸지 않고 이 명령에만 토큰을 넣는다."""
    token = run("gh", "auth", "token", "--user", GITHUB_ACCOUNT).strip()
    return run("gh", *arguments, env={**os.environ, "GH_TOKEN": token}, **options)


class Step:
    """단계마다 걸린 시간을 남긴다."""

    def __init__(self, title):
        self.title = title

    def __enter__(self):
        self.start = time.monotonic()

    def __exit__(self, kind, *_):
        print(f"{'실패' if kind else '완료'}  {time.monotonic() - self.start:5.0f}초  {self.title}", flush=True)


# 버전과 변경 사항

def project_value(name):
    values = set(re.findall(rf"\b{name} = ([^;]+);", (ROOT / "AgentUsage.xcodeproj/project.pbxproj").read_text()))
    if len(values) != 1:
        raise Stop(f"{name}이 빌드 설정마다 다릅니다: {sorted(values)}")
    return values.pop()


def release_notes(version):
    path = ROOT / f"docs/release-notes/{version}.md"
    if not path.is_file():
        raise Stop(f"변경 사항이 없습니다: {path.relative_to(ROOT)}")
    heading, _, body = path.read_text().partition("\n")
    if heading != f"# {version}" or not body.strip():
        raise Stop(f"변경 사항의 첫 줄은 '# {version}'이고 내용이 있어야 합니다")
    return body.strip() + "\n"


def appcast(channel, tag, version, build, notes, size, signature):
    url = f"https://github.com/{REPOSITORY}/releases/download/{tag}/{DMG_NAME}"
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>{CHANNELS[channel]["name"]}</title>
        <item>
            <title>{escape(version)}</title>
            <pubDate>{time.strftime("%a, %d %b %Y %H:%M:%S +0000", time.gmtime())}</pubDate>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>
            <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
            <description sparkle:format="plain-text">{escape(notes)}</description>
            <enclosure url={quoteattr(url)} length="{size}" type="application/octet-stream" sparkle:edSignature={quoteattr(signature)}/>
        </item>
    </channel>
</rss>
"""


def cask(version, sha256):
    return f"""cask "agent-usage" do
  version "{version}"
  sha256 "{sha256}"

  url "https://github.com/{REPOSITORY}/releases/download/v#{{version}}/{DMG_NAME}"
  name "AgentUsage"
  desc "Menu bar usage monitor for Claude, Codex, and Antigravity"
  homepage "https://github.com/{REPOSITORY}"

  livecheck do
    url "{PAGES}/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "AgentUsage.app"
  binary "#{{appdir}}/AgentUsage.app/Contents/Resources/agentusage"
end
"""


# 게시할 수 있는 상태인지

def published_build(channel):
    try:
        with urllib.request.urlopen(f"{PAGES}/{CHANNELS[channel]['feed']}?{time.time()}", timeout=20) as response:
            return int(re.search(r"<sparkle:version>(\d+)<", response.read().decode()).group(1))
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return 0
        raise


def check_source(channel, tag, build, candidate, publish):
    """게시할 커밋을 정한다. 이미 올린 Release의 피드만 남았으면 이어서 해야 한다고 알린다."""
    if git("status", "--porcelain"):
        raise Stop("커밋하지 않은 변경이 있습니다")
    commit = git("rev-parse", "HEAD")
    if candidate:
        git("fetch", "-q", "origin", "tag", candidate)
        changed = git("diff", "--name-only", candidate, "HEAD").splitlines()
        product = [path for path in changed if not path.endswith(".md") or path.startswith("docs/release-notes/")]
        if product:
            raise Stop(f"시험판 {candidate} 뒤에 바뀐 파일이 있습니다: {', '.join(product[:5])}")
    if not publish:
        return commit, False
    if json.loads(github("api", f"repos/{REPOSITORY}"))["private"]:
        raise Stop("저장소가 비공개라 사용자가 DMG를 받을 수 없습니다. 공개한 뒤 게시하세요")
    git("fetch", "-q", "origin", "main")
    if commit != git("rev-parse", "origin/main"):
        raise Stop("게시할 커밋이 origin/main과 다릅니다")
    is_newer = build > published_build(channel)
    published = git("ls-remote", "--tags", "origin", f"refs/tags/{tag}").split()
    if published:
        if published[0] == commit and is_newer:
            return commit, True
        raise Stop(f"{tag}는 이미 게시했습니다")
    # 초안이 둘이면 어느 것이 공개될지 정해져 있지 않다.
    drafts = [item for item in json.loads(github("api", f"repos/{REPOSITORY}/releases?per_page=100"))
              if item["draft"] and item["tag_name"] == tag]
    if drafts:
        raise Stop(f"올리다 만 {tag} 초안이 있습니다. 지운 뒤 다시 실행하세요: {drafts[0]['html_url']}")
    if not is_newer:
        raise Stop(f"빌드 번호 {build}는 게시된 {channel} 빌드보다 커야 합니다")
    return commit, False


def copy_source(commit, folder):
    """정한 커밋의 파일만 꺼내 만든다. 만드는 동안 작업 폴더가 바뀌어도 섞이지 않는다."""
    folder.mkdir()
    archive = folder.parent / "source.tar"
    git("archive", "--format=tar", "-o", archive, commit)
    run("tar", "-xf", archive, "-C", folder)


# 만들기

def build_app(source, channel, version, build, work):
    settings = CHANNELS[channel]
    config = work / "release.xcconfig"
    # xcconfig는 //를 주석으로 읽는다.
    feed = f"{PAGES}/{settings['feed']}".replace("//", "/$(SLASH)")
    config.write_text(
        f"""#include "{source / 'Config/Release.xcconfig'}"
SLASH = /
SUFeedURL = {feed}
PRODUCT_NAME = {settings["name"]}
PRODUCT_BUNDLE_IDENTIFIER = {settings["id"]}
AGENTUSAGE_APP_NAME = {settings["name"]}
AGENTUSAGE_RELEASE_CHANNEL = {channel}
AGENTUSAGE_RELEASE_VERSION = {version}
""")
    archive = work / "AgentUsage.xcarchive"
    run(
        "xcodebuild", "archive", "-project", source / "AgentUsage.xcodeproj", "-scheme", "AgentUsage", "-configuration",
        "Release", "-destination", "generic/platform=macOS", "-xcconfig", config, "-archivePath", archive,
        "-derivedDataPath", work / "derived", f"CODE_SIGN_IDENTITY={CERTIFICATE}")
    app = archive / f"Products/Applications/{settings['name']}.app"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    expected = {
        "CFBundleIdentifier": settings["id"], "CFBundleVersion": str(build), "SUFeedURL": f"{PAGES}/{settings['feed']}",
        "SUPublicEDKey": public_key(source),
        "AgentUsageReleaseVersion": version, "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True,
    }
    for key, value in expected.items():
        if info.get(key) != value:
            raise Stop(f"앱의 {key}가 다릅니다: {info.get(key)!r}")
    return app


def public_key(source):
    return re.search(r"^SUPublicEDKey = (.+)$", (source / "Config/Release.xcconfig").read_text(), re.M).group(1)


def sign(path, *options):
    run("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", CERTIFICATE, *options, path)


def sign_app(source, app):
    # Sparkle은 자기 서명으로 배포되어 안쪽부터 다시 서명해야 공증을 통과한다.
    sparkle = app / "Contents/Frameworks/Sparkle.framework"
    for part in ["XPCServices/Downloader.xpc", "XPCServices/Installer.xpc", "Autoupdate", "Updater.app"]:
        sign(sparkle / "Versions/B" / part)
    sign(sparkle)
    sign(app, "--entitlements", source / "AgentUsage/AgentUsage.entitlements")
    run("codesign", "--verify", "--deep", "--strict", app)


def make_dmg(source, app, dmg):
    tool = shutil.which("dmgbuild") or Path.home() / ".local/bin/dmgbuild"
    assets = source / "Scripts/dmg-assets"
    run(
        tool, "-s", assets / "dmgbuild-settings.py", "-D", f"app={app}", "-D", f"assets={assets}", app.stem, dmg)
    run("codesign", "--force", "--timestamp", "--sign", CERTIFICATE, dmg)


def notarize(dmg):
    """DMG의 공증은 그 안의 앱에도 적용된다."""
    with Step("공증"):
        answer = json.loads(
            run("xcrun", "notarytool", "submit", dmg, "--keychain-profile", NOTARY_PROFILE, "--wait", "--output-format", "json"))
        if answer.get("status") != "Accepted":
            log = run("xcrun", "notarytool", "log", answer["id"], "--keychain-profile", NOTARY_PROFILE)
            raise Stop(f"공증을 받지 못했습니다: {answer.get('status')}\n{log[-3000:]}")
        run("xcrun", "stapler", "staple", dmg)
        run("xcrun", "stapler", "validate", dmg)
        run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", dmg)


def test(source, work):
    with Step("Rust 시험"):
        run("cargo", "test", "--locked", "--quiet", "--manifest-path", source / "core/Cargo.toml", "--target-dir", work / "cargo")
    with Step("앱 시험"):
        run(
            "xcodebuild", "test", "-project", source / "AgentUsage.xcodeproj", "-scheme", "AgentUsage", "-destination",
            "platform=macOS,arch=arm64", "-derivedDataPath", work / "derived-tests", "-test-timeouts-enabled", "YES")


def hidden_services(channel):
    """이 Mac의 앱에서 사용자가 숨긴 서비스. 숨긴 계정은 명령줄에도 나오지 않는다."""
    path = Path.home() / f"Library/Preferences/{CHANNELS[channel]['id']}.plist"
    stored = plistlib.loads(path.read_bytes()).get("AgentUsage.accounts") if path.exists() else None
    return {account.split(":")[0] for account in json.loads(stored).get("hidden", [])} if stored else set()


def read_since(start, accounts):
    """만든 앱이 직접 읽은 서비스. 막혔거나 실패해 마지막 값을 보인 계정은 세지 않는다."""
    def is_read(account):
        fetched = account.get("fetched_at")
        if not account.get("is_current") or not account.get("limits") or not fetched:
            return False
        return datetime.datetime.fromisoformat(fetched).timestamp() >= start

    return {account["service"] for account in accounts if is_read(account)}


def unread(accounts, read, hidden):
    """읽지 못한 서비스와, 사용자가 숨겨 볼 수 없는 서비스. 계정 하나만 숨긴 서비스는 보이는 계정이 있으므로 읽어야 한다."""
    missing = {"claude", "codex", "antigravity"} - read
    skipped = missing & (hidden - {account["service"] for account in accounts})
    return missing - skipped, skipped


def check_live(app, channel):
    """만든 앱으로 이 Mac의 계정을 실제로 조회한다. 숨기지 않은 서비스를 하나라도 읽지 못하면 멈춘다."""
    command = app / "Contents/Resources/agentusage"
    # 조회 시각은 초까지만 오므로, 설치된 앱이 같은 초에 읽은 값과 섞이지 않게 다음 초에 시작한다.
    start, read = int(time.time()) + 1, set()
    time.sleep(start - time.time())
    for attempt in range(3):
        # 설치된 앱이 방금 읽은 값은 10초 동안 그대로 준다. 그 값으로는 만든 앱의 조회를 확인한 것이 아니다.
        if attempt:
            time.sleep(11)
        result = subprocess.run([str(command), "refresh", "--json"], capture_output=True, text=True, timeout=120)
        accounts = json.loads(result.stdout or "{}").get("accounts", [])
        read |= read_since(start, accounts)
        missing, skipped = unread(accounts, read, hidden_services(channel))
        if not missing:
            break
    if skipped:
        print(f"조회하지 않음(이 Mac의 앱에서 숨김): {', '.join(sorted(skipped))}", flush=True)
    if missing:
        raise Stop(f"실제 계정을 조회하지 못했습니다: {', '.join(sorted(missing))}")


def check_updates_from_previous(channel, app, dmg, feed, work):
    """이전에 게시한 앱이 이 앱을 업데이트로 받아들이는지 본다. 앱 서명이나 업데이트 서명 키가 달라지면 Sparkle이 거부하고, 앱 서명이 다르면 키체인 접근도 끊긴다."""
    releases = json.loads(github("release", "list", "-R", REPOSITORY, "--json", "tagName,isPrerelease,isDraft", "--limit", "30"))
    previous = next(
        (item["tagName"] for item in releases if not item["isDraft"] and item["isPrerelease"] == (channel == "staging")), None)
    if not previous:
        return
    folder = work / "previous"
    github("release", "download", previous, "-R", REPOSITORY, "-p", DMG_NAME, "-D", folder)
    mount = work / "mount"
    run("hdiutil", "attach", folder / DMG_NAME, "-nobrowse", "-readonly", "-mountpoint", mount)
    try:
        installed = mount / f"{app.stem}.app"
        key = plistlib.loads((installed / "Contents/Info.plist").read_bytes())["SUPublicEDKey"]
        output = subprocess.run(["codesign", "-d", "-r-", str(installed)], capture_output=True, text=True, check=True).stdout
    finally:
        run("hdiutil", "detach", mount)
    requirement = re.search(r"^designated => (.+)$", output, re.M).group(1)
    run("codesign", "--verify", f"-R={requirement}", app)
    check_signatures(key, dmg, feed)


def check_signatures(key, dmg, feed):
    """사용자의 앱처럼 앱에 든 공개 키로 확인한다. sign_update --verify는 서명한 키체인의 키를 다시 쓴다."""
    text = feed.read_bytes()
    body, _, trailer = text.rpartition(b"<!-- sparkle-signatures:")
    feed_signature = re.search(rb"edSignature: (\S+)", trailer).group(1).decode()
    if int(re.search(rb"length: (\d+)", trailer).group(1)) != len(body):
        raise Stop("피드에서 서명한 길이가 맞지 않습니다")
    dmg_signature = re.search(rb'sparkle:edSignature="([^"]+)"', body).group(1).decode()
    with tempfile.NamedTemporaryFile(suffix=".xml") as signed:
        signed.write(body)
        signed.flush()
        run("swift", ROOT / "Scripts/verify-signature.swift", key, feed_signature, signed.name, dmg_signature, dmg)


def make_appcast(source, channel, tag, version, build, notes, dmg, work):
    tool = next(work.glob("derived/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"))
    signature = run(tool, "--account", UPDATE_KEY_ACCOUNT, "-p", dmg).strip()
    feed = work / "appcast.xml"
    feed.write_text(appcast(channel, tag, version, build, notes, dmg.stat().st_size, signature))
    # 피드 서명은 파일 끝에 붙는다. 그 뒤에는 고치지 않는다.
    run(tool, "--account", UPDATE_KEY_ACCOUNT, feed)
    check_signatures(public_key(source), dmg, feed)
    return feed


# 게시

def publish_release(channel, tag, commit, notes, files):
    options = ["--prerelease"] if channel == "staging" else ["--latest"]
    with tempfile.NamedTemporaryFile("w", suffix=".md") as body:
        body.write(notes)
        body.flush()
        # 파일을 모두 올린 뒤에만 보이게 한다.
        github("release", "create", tag, *files, "-R", REPOSITORY, "--target", commit, "--title", tag,
               "--notes-file", body.name, "--draft")
        github("release", "edit", tag, "-R", REPOSITORY, "--draft=false", *options)


def publish_feed(channel, tag, feed, work):
    pages = work / "pages"
    remote = git("remote", "get-url", "origin")
    if git("ls-remote", "--heads", "origin", "gh-pages"):
        run("git", "clone", "-q", "--depth", "1", "--branch", "gh-pages", remote, pages)
    else:
        run("git", "init", "-q", "-b", "gh-pages", pages)
        run("git", "-C", pages, "remote", "add", "origin", remote)
        (pages / ".nojekyll").touch()
    target = pages / CHANNELS[channel]["feed"]
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(feed, target)
    run("git", "-C", pages, "add", "-A")
    if not run("git", "-C", pages, "status", "--porcelain").strip():
        return
    identity = ["-c", f"user.name={git('config', 'user.name')}", "-c", f"user.email={git('config', 'user.email')}"]
    run("git", "-C", pages, *identity, "commit", "-q", "-m", f"chore: publish the update feed for {tag}")
    run("git", "-C", pages, "push", "-q", "origin", "gh-pages")


def fetch(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def check_public_dmg(tag, dmg):
    """사용자가 받는 주소에서 같은 파일이 오는지 확인한다. 피드를 올리기 전에 본다."""
    try:
        public = fetch(f"https://github.com/{REPOSITORY}/releases/download/{tag}/{DMG_NAME}")
    except urllib.error.URLError as error:
        raise Stop(f"게시한 DMG를 받을 수 없습니다({error}). 피드는 올리지 않았습니다. 같은 명령으로 이어서 할 수 있습니다")
    if hashlib.sha256(public).digest() != hashlib.sha256(dmg.read_bytes()).digest():
        raise Stop("게시한 DMG가 만든 파일과 다릅니다. 피드는 올리지 않았습니다")


def wait_until_public(channel, feed):
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline:
        try:
            if fetch(f"{PAGES}/{CHANNELS[channel]['feed']}?{time.time()}") == feed.read_bytes():
                return
        except urllib.error.URLError:
            pass
        time.sleep(5)
    raise Stop("10분 안에 업데이트 피드가 바뀌지 않았습니다. GitHub Pages 상태를 확인하세요. 이미 게시한 파일은 그대로 둡니다")


def make(options, source, shown, tag, build, notes, dmg, work):
    with Step("빌드"):
        app = build_app(source, options.channel, shown, build, work)
    with Step("서명과 DMG"):
        sign_app(source, app)
        make_dmg(source, app, dmg)
    # 공증은 Apple 서버를 기다리는 일이라 시험과 함께 돌린다.
    with concurrent.futures.ThreadPoolExecutor() as pool:
        notarization = None if options.skip_notarization else pool.submit(notarize, dmg)
        test(source, work)
        with Step("실제 계정 조회"):
            check_live(app, options.channel)
        if notarization:
            notarization.result()
    with Step("업데이트 피드"):
        make_appcast(source, options.channel, tag, shown, build, notes, dmg, work)
    if options.publish:
        with Step("이전 버전에서 업데이트할 수 있는지"):
            check_updates_from_previous(options.channel, app, dmg, work / "appcast.xml", work)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("channel", choices=CHANNELS)
    parser.add_argument("--candidate", type=int, help="시험판 회차")
    parser.add_argument("--from", dest="source", metavar="TAG", help="운영으로 올릴 시험판")
    parser.add_argument("--publish", action="store_true", help="만들어 확인한 뒤 게시")
    parser.add_argument("--skip-notarization", action="store_true", help="공증 없이 만들기만 확인. 게시할 수 없음")
    parser.add_argument("--tap", type=Path, help="운영 게시 뒤 Cask를 쓸 homebrew-tap 폴더")
    parser.add_argument("--output", type=Path, default=ROOT / ".work/release", help="DMG와 피드를 남길 폴더")
    options = parser.parse_args()
    if options.publish and options.skip_notarization:
        parser.error("공증하지 않은 앱은 게시할 수 없습니다")
    if options.tap and not (options.publish and options.channel == "prod"):
        parser.error("Cask는 운영판을 게시할 때만 씁니다")
    version, build = project_value("MARKETING_VERSION"), int(project_value("CURRENT_PROJECT_VERSION"))
    if options.channel == "staging":
        if not options.candidate or options.candidate < 1:
            parser.error("시험판에는 --candidate가 필요합니다")
        shown = f"{version}-stg.{options.candidate}"
    else:
        if not re.fullmatch(rf"v{re.escape(version)}-stg\.\d+", options.source or ""):
            parser.error(f"운영에는 --from v{version}-stg.N이 필요합니다")
        shown = version
    tag = f"v{shown}"
    start = time.monotonic()
    notes = release_notes(version)
    print(f"{tag} (빌드 {build})", flush=True)

    with tempfile.TemporaryDirectory(prefix="agentusage-release.") as folder:
        work = Path(folder).resolve()
        source, dmg, feed = work / "source", work / DMG_NAME, work / "appcast.xml"
        with Step("소스 확인"):
            commit, is_resuming = check_source(options.channel, tag, build, options.source, options.publish)
            copy_source(commit, source)
        if is_resuming:
            with Step("올린 파일 받기"):
                github("release", "download", tag, "-R", REPOSITORY, "-p", dmg.name, "-p", feed.name, "-D", work)
                check_signatures(public_key(source), dmg, feed)
        else:
            make(options, source, shown, tag, build, notes, dmg, work)
            if options.publish:
                with Step("Release 게시"):
                    publish_release(options.channel, tag, commit, notes, [dmg, feed])
        if options.publish:
            with Step("공개된 DMG 확인"):
                check_public_dmg(tag, dmg)
            with Step("업데이트 피드 게시"):
                publish_feed(options.channel, tag, feed, work)
                wait_until_public(options.channel, feed)
        options.output.mkdir(parents=True, exist_ok=True)
        for path in [dmg, feed]:
            shutil.copy2(path, options.output / path.name)
        if options.tap:
            path = options.tap / "Casks/agent-usage.rb"
            path.write_text(cask(version, hashlib.sha256(dmg.read_bytes()).hexdigest()))
            print(f"Cask를 썼습니다. 확인한 뒤 커밋하세요: {path}")
    print(f"{'게시했습니다' if options.publish else '만들었습니다'}: {options.output} ({time.monotonic() - start:.0f}초)")


if __name__ == "__main__":
    try:
        main()
    except Stop as problem:
        sys.exit(f"멈춤: {problem}")
