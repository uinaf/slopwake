const button = document.querySelector("button");
const commands = Array.from(document.querySelectorAll(".brew code"), line => line.textContent);
let reset;

button.hidden = !navigator.clipboard;
button.addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(commands.join("\n"));
    button.textContent = "copied ✓";
  } catch {
    button.textContent = "copy failed";
  }
  clearTimeout(reset);
  reset = setTimeout(() => { button.textContent = "copy ⧉"; }, 2000);
});
