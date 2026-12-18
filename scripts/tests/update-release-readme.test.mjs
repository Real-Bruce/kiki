import assert from "node:assert/strict";
import test from "node:test";
import { syncReadmes } from "../update-release-readme.mjs";

const repo = "example/kiki";
const base = `https://github.com/${repo}/releases`;
const windows = { repo, platform: "windows", version: "2.0.11" };
const macos = { repo, platform: "macos", version: "0.16.4", notarized: false };
const initial = `<!-- release:windows -->
[Windows 2.0.10](${base}/download/v2.0.10/kiki-v2.0.10-windows-x64-setup.exe)
<!-- /release:windows -->

手写安装说明

<!-- release:macos -->
[macOS 0.16.3](${base}/download/macos-v0.16.3/kiki-v0.16.3-macos-arm64.dmg)
<!-- /release:macos -->
`;

function fixture() {
  const files = { "README.md": "English\n" + initial, "README.zh-CN.md": "中文\n" + initial };
  const commits = [];
  const api = (endpoint, body) => {
    const sha = `head-${commits.length}`;
    if (endpoint === `repos/${repo}/git/ref/heads/main`) return { object: { sha } };
    if (endpoint.startsWith(`repos/${repo}/releases/tags/`)) {
      const tag = endpoint.split("/").at(-1);
      const [platform, version] = tag.split("-v");
      const suffix = platform === "macos" ? "macos-arm64.dmg" : "windows-x64-setup.exe";
      const installer = `kiki-v${version}-${suffix}`;
      return {
        tag_name: tag, html_url: `${base}/tag/${tag}`,
        draft: false, prerelease: false, published_at: "2026-12-18T00:00:00Z",
        assets: [installer, installer + ".sha256"].map(name => ({
          name, state: "uploaded", size: 100, browser_download_url: `${base}/download/${tag}/${name}`,
        })),
      };
    }
    for (const [path, text] of Object.entries(files)) {
      if (endpoint === `repos/${repo}/contents/${path}?ref=${sha}`) {
        return { type: "file", encoding: "base64", content: Buffer.from(text).toString("base64") };
      }
    }
    assert.equal(endpoint, "graphql");
    assert.match(body.query, /createCommitOnBranch/);
    const { branch, expectedHeadOid, fileChanges } = body.variables.input;
    assert.deepEqual(branch, { repositoryNameWithOwner: repo, branchName: "main" });
    if (expectedHeadOid !== sha) throw new Error("main 已变更");
    commits.push(fileChanges.additions.map(file => file.path));
    for (const { path, contents } of fileChanges.additions) {
      files[path] = Buffer.from(contents, "base64").toString();
    }
    return { data: { createCommitOnBranch: { commit: { oid: `head-${commits.length}` } } } };
  };
  return { api, files, commits };
}

test("首个 Windows 独立版替换联合版，保留 macOS 和正文，重复运行无提交", () => {
  const { api, files, commits } = fixture();
  syncReadmes(windows, api);
  assert.ok(files["README.md"].startsWith("English\n<!-- release:windows -->\n[Download Windows 2.0.11 (.exe)]"));
  assert.ok(files["README.zh-CN.md"].startsWith("中文\n<!-- release:windows -->\n[下载 Windows 2.0.11（EXE）]"));
  for (const text of Object.values(files)) {
    assert.ok(text.includes(`(${base}/download/windows-v2.0.11/kiki-v2.0.11-windows-x64-setup.exe)`));
    assert.ok(text.includes(`(${base}/tag/windows-v2.0.11)`));
    assert.ok(text.endsWith(initial.slice(initial.indexOf("<!-- /release:windows -->"))));
  }
  syncReadmes(windows, api);
  assert.deepEqual(commits, [Object.keys(files)]);
});

test("macOS 单独更新版本、直链和公证提示，旧任务不能回退版本", () => {
  const { api, files, commits } = fixture();
  syncReadmes(macos, api);
  assert.match(files["README.md"], /Download macOS 0\.16\.4 \(\.dmg\).*\n\n.*not been notarized/);
  assert.match(files["README.zh-CN.md"], /下载 macOS 0\.16\.4（DMG）.*\n\n.*未经 Apple 公证/);
  syncReadmes({ ...macos, version: "0.16.10", notarized: true }, api);
  syncReadmes({ ...macos, version: "0.16.9" }, api);
  assert.equal(commits.length, 2);
  for (const text of Object.values(files)) {
    assert.ok(text.includes(initial.slice(0, initial.indexOf("<!-- release:macos -->"))));
    assert.ok(text.includes(`(${base}/download/macos-v0.16.10/kiki-v0.16.10-macos-arm64.dmg)`));
    assert.ok(text.includes(`(${base}/tag/macos-v0.16.10)`));
    assert.doesNotMatch(text, /not been notarized|未经 Apple 公证/);
  }
});

test("并发发布发生冲突后重读 main，保留另一平台的新链接和手写修改", () => {
  const { api, files, commits } = fixture();
  syncReadmes(windows, (endpoint, body) => {
    if (endpoint === "graphql" && commits.length === 0) {
      files["README.md"] += "Manual edits\n";
      syncReadmes(macos, api);
    }
    return api(endpoint, body);
  });
  assert.equal(commits.length, 2);
  assert.ok(files["README.md"].endsWith("Manual edits\n"));
  for (const text of Object.values(files)) {
    assert.ok(text.includes(`(${base}/tag/macos-v0.16.4)`));
    assert.ok(text.includes(`(${base}/tag/windows-v2.0.11)`));
  }
});

test("草稿、预发布、链接错误和附件不完整时不提交", () => {
  const { api, commits } = fixture();
  for (const damage of [
    r => r.draft = true,
    r => r.prerelease = true,
    r => r.html_url = base,
    r => r.assets.pop(),
    r => r.assets[0].size = 0,
    r => r.assets[0].state = "new",
    r => r.assets[0].browser_download_url = base,
  ]) {
    assert.throws(() => syncReadmes(macos, (endpoint, body) => {
      const response = api(endpoint, body);
      if (response.assets) damage(response);
      return response;
    }), /正式发布页|发布附件/);
  }
  assert.equal(commits.length, 0);
});

test("任一语言的标记损坏或版本更新时，两份文档均不写入", () => {
  const { api, files, commits } = fixture();
  const marker = "<!-- release:windows -->";
  for (const replacement of ["", marker + marker, marker + "<!-- release:macos -->"]) {
    files["README.zh-CN.md"] = initial.replace(marker, replacement);
    assert.throws(() => syncReadmes(windows, api), /下载区标记/);
  }
  files["README.zh-CN.md"] = initial.replaceAll("2.0.10", "2.1.0");
  syncReadmes(windows, api);
  assert.equal(commits.length, 0);
});

test("main 未变化时向工作流报告写入错误", () => {
  const { api } = fixture();
  assert.throws(() => syncReadmes(windows, endpoint => {
    if (endpoint === "graphql") return { errors: [{ message: "permission denied" }] };
    return api(endpoint);
  }), /permission denied/);
});
