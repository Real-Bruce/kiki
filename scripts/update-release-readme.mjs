import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const readmes = ["README.md", "README.zh-CN.md"];
const commitMutation = `
  mutation($input: CreateCommitOnBranchInput!) {
    createCommitOnBranch(input: $input) { commit { oid } }
  }`;

function github(endpoint, body) {
  const args = ["api", endpoint];
  if (body) args.push("--method", "POST", "--input", "-");
  return JSON.parse(execFileSync("gh", args, { input: JSON.stringify(body), encoding: "utf8" }));
}

function publishedLinks(api, repo, tag, installer) {
  const release = api(`repos/${repo}/releases/tags/${tag}`);
  const base = `https://github.com/${repo}/releases`;
  if (release.tag_name !== tag || release.draft || release.prerelease || !release.published_at ||
      release.html_url !== `${base}/tag/${tag}`) {
    throw new Error(`未找到对应的正式发布页 ${tag}`);
  }
  function uploaded(name) {
    const asset = release.assets.find(asset => asset.name === name);
    if (asset?.state !== "uploaded" || !(asset.size > 0) ||
        asset.browser_download_url !== `${base}/download/${tag}/${name}`) {
      throw new Error(`发布附件缺失或无效 ${name}`);
    }
    return asset.browser_download_url;
  }
  uploaded(`${installer}.sha256`);
  return { download: uploaded(installer), page: release.html_url };
}

function render(text, path, { platform, version, notarized }, { download, page }) {
  const start = `<!-- release:${platform} -->`;
  const end = `<!-- /release:${platform} -->`;
  const marker = text.indexOf(start);
  const from = marker + start.length;
  const to = text.indexOf(end);
  const block = text.slice(from, to);
  if (marker < 0 || to <= from || text.lastIndexOf(start) !== marker ||
      text.lastIndexOf(end) !== to || block.includes("<!--")) {
    throw new Error(`${path} 的 ${platform} 下载区标记缺失、重复或嵌套`);
  }

  // 旧的 Windows 联合版使用 vX.Y.Z 标签，安装包文件名仍有独立版本号。
  const mac = platform === "macos";
  const current = block.match(/\/kiki-v(\d+\.\d+\.\d+)-(macos-arm64\.dmg|windows-x64-setup\.exe)\)/);
  if (!current || !current[2].startsWith(platform + "-")) {
    throw new Error(`无法识别 ${path} 中的 ${platform} 安装包版本`);
  }
  if (current[1].localeCompare(version, "en", { numeric: true }) > 0) return null;

  const chinese = path === "README.zh-CN.md";
  const name = `${mac ? "macOS" : "Windows"} ${version}`;
  const extension = mac ? "dmg" : "exe";
  const label = chinese ? `下载 ${name}（${extension.toUpperCase()}）` : `Download ${name} (.${extension})`;
  const notes = chinese ? "发布说明与 SHA-256 校验文件" : "Release notes and SHA-256";
  let content = `[${label}](${download}) · [${notes}](${page})`;
  if (mac && !notarized) {
    content += chinese
      ? "\n\n此版本使用临时签名，未经 Apple 公证，系统可能阻止打开。"
      : "\n\nThis build has an ad hoc signature and has not been notarized by Apple. macOS may block it from opening.";
  }
  return text.slice(0, from) + "\n" + content + "\n" + text.slice(to);
}

export function syncReadmes(options, api) {
  const { repo, platform, version } = options;
  const tag = `${platform}-v${version}`;
  const suffix = platform === "macos" ? "macos-arm64.dmg" : "windows-x64-setup.exe";
  const links = publishedLinks(api, repo, tag, `kiki-v${version}-${suffix}`);
  const mainHead = () => api(`repos/${repo}/git/ref/heads/main`).object.sha;

  // 两种语言使用同一份 main 快照。并发发布或人工提交推进 main 时，基于新快照重算。
  let head = mainHead();
  for (let attempt = 1; ; attempt++) {
    const additions = [];
    for (const path of readmes) {
      const file = api(`repos/${repo}/contents/${path}?ref=${head}`);
      if (file.type !== "file" || file.encoding !== "base64") throw new Error(`无法读取 ${path}`);
      const text = Buffer.from(file.content, "base64").toString("utf8");
      const updated = render(text, path, options, links);
      if (updated === null) return `README 已有更新版本，跳过 ${tag}`;
      if (updated !== text) additions.push({ path, contents: Buffer.from(updated).toString("base64") });
    }
    if (!additions.length) return `README 已是 ${tag}`;
    const input = {
      branch: { repositoryNameWithOwner: repo, branchName: "main" },
      expectedHeadOid: head,
      message: { headline: `docs(readme): update downloads for ${tag}` },
      fileChanges: { additions },
    };
    try {
      const result = api("graphql", { query: commitMutation, variables: { input } });
      const oid = result.data?.createCommitOnBranch?.commit?.oid;
      if (!oid) throw new Error(`README 提交失败 ${JSON.stringify(result.errors)}`);
      return `已更新 ${tag} 的 README，提交 ${oid}`;
    } catch (error) {
      if (attempt >= 3) throw error;
      const latest = mainHead();
      if (latest === head) throw error;
      head = latest;
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const option = process.argv[2];
  const { GITHUB_ACTIONS, GITHUB_REPOSITORY: repo, GITHUB_REF_NAME: tag, NOTARIZED } = process.env;
  if (GITHUB_ACTIONS !== "true" || !repo || !tag) throw new Error("请从 GitHub Actions 发布任务运行");
  const version = execFileSync("scripts/release-version.sh", [option, tag], { encoding: "utf8" }).trim();
  console.log(syncReadmes({ repo, platform: option.slice(2), version, notarized: NOTARIZED === "true" }, github));
}
