// What an app's own script does with a page: it waits for its pictures before it shows them, and hears its questions open.
export default function mount(screen) {
  const at = (id) => screen.querySelector(`#${id}`);
  const names = ["late", "lost"];
  for (const name of names) {
    const img = at(name);
    const heard = (e) => {
      img.setAttribute("data-shown", e.type);
      at("sizes").textContent = names.map((n) => `${n} ${at(n).getAttribute("data-shown")} ${at(n).complete} ${at(n).naturalWidth}x${at(n).naturalHeight}`).join(", ");
    };
    for (const type of ["load", "error"]) img.addEventListener(type, heard, { once: true });
    img.src = name === "late" ? "/shell/img/wide.png" : "/shell/img/none.png";
  }
  for (const id of ["q1", "q2"]) at(id).addEventListener("toggle", () => { at("log").textContent = `q1 ${at("q1").open}, q2 ${at("q2").open}`; });
  at("to-foot").addEventListener("click", () => at("foot").scrollIntoView({ block: "center", behavior: "smooth" }));
  const panel = (to) => () => { screen.querySelector(".layout").setAttribute("data-panel", to); at("log").textContent = `panel ${to}, word ${at("word").value}`; };
  at("filter").addEventListener("click", panel("open"));
  for (const shuts of [at("done"), screen.querySelector(".scrim")]) shuts.addEventListener("click", panel("closed"));
  // A document read with fetch is a link to its bytes, as one that needs the reader's session is.
  fetch("/shell/img/paper.pdf").then((res) => res.arrayBuffer()).then((bytes) => {
    at("paper").href = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
  });
  return () => {};
}
