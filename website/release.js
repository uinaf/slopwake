async function showDownload() {
  const response = await fetch("https://api.github.com/repos/uinaf/slopwake/releases/latest", {
    credentials: "omit",
    referrerPolicy: "no-referrer",
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) return;
  const { tag_name: tag, immutable, assets } = await response.json();
  if (!immutable || typeof tag !== "string" || !/^v\d+\.\d+\.\d+$/.test(tag)) return;
  const name = `slopwake-${tag.slice(1)}-macos-universal.zip`;
  if (!assets.some(asset => asset.name === name && asset.state === "uploaded")) return;
  const releases = "https://github.com/uinaf/slopwake/releases";
  const link = document.querySelector("#release");
  link.href = `${releases}/tag/${tag}`;
  link.textContent = tag;
  document.querySelector(".download").href = `${releases}/download/${tag}/${name}`;
}

showDownload().catch(() => console.warn("Could not load the latest slopwake download."));
