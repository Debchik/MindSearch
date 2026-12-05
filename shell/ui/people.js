// Local People Search in the existing desktop home. All user data is rendered
// as text or local JPEG bytes; never interpret names/paths as markup.
"use strict";
(() => {
  const panel = document.createElement("section");
  panel.className = "people-panel";
  panel.setAttribute("aria-label", "People Search");
  for (const event of ["click", "mousedown", "keydown"]) {
    panel.addEventListener(event, e => e.stopPropagation());
  }
  const el = (tag, text, cls) => {
    const node = document.createElement(tag);
    if (text != null) node.textContent = text;
    if (cls) node.className = cls;
    return node;
  };
  const button = (text, fn, primary = false) => {
    const b = el("button", text, "button" + (primary ? " primary" : ""));
    b.type = "button";
    b.onclick = () => action(fn);
    return b;
  };
  const row = (...nodes) => { const r = el("div", null, "people-row"); r.append(...nodes); return r; };
  const img = (bytes) => {
    const image = el("img", null, "people-thumb");
    image.alt = "Face observation";
    image.src = "data:image/jpeg;base64," + bytes;
    return image;
  };
  const label = g => g.name || (g.status === "ignored" ? "Stranger" : "Unknown") + " #" + g.id;
  const status = el("p", "Checking People runtime…", "people-status");
  status.setAttribute("aria-live", "polite");
  const content = el("div");
  panel.append(el("h2", "People Search"), status, content);
  let snapshot, mode = "game", groupId = null, offset = 0, showStrangers = false;
  let faces = [], selected = new Set(), draft = "", signature = "", pending = null, busy = false;
  let answered = 0, reviewed = 0, paused = false;
  const skipped = new Set();
  const nextQuestion = () => snapshot?.groups.find(g =>
    g.status === "unknown" && g.review_after <= Date.now() / 1000 && !skipped.has(g.id));
  const getGroup = id => snapshot?.groups.find(g => g.id === id);
  const rpc = (op, args = {}) => ask({ op, ...args });
  const targets = (except, includeUnknown = true) => {
    const select = el("select");
    select.setAttribute("aria-label", "Destination group");
    select.append(new Option("Choose a person or group", ""));
    for (const g of snapshot.groups) {
      if (g.id !== except && (includeUnknown || g.status === "named")) {
        select.append(new Option(label(g), String(g.id)));
      }
    }
    return select;
  };
  function updateStatus() {
    if (!snapshot) return;
    if (!snapshot.available) status.textContent = "People runtime is not prepared. Run scripts/people-windows.ps1.";
    else if (!snapshot.enabled) status.textContent = "Off — no new faces are processed.";
    else {
      const known = snapshot.groups.filter(g => g.status === "named").length;
      const count = snapshot.groups.filter(g => g.status === "named" || g.status === "ignored")
        .reduce((n, g) => n + g.count, 0);
      const phase = snapshot.phase === "faces" ? "Scanning faces: " + snapshot.done + "/" + snapshot.total
        : snapshot.phase === "clustering" ? "Grouping faces…"
        : snapshot.phase === "ready" ? "Face pass ready" : snapshot.phase;
      status.textContent = phase + " · " + known + " known people · " + count + " reviewed observations"
        + (snapshot.errors ? " · " + snapshot.errors + " file errors" : "")
        + (snapshot.message ? " — " + snapshot.message : "");
    }
  }
  function questionKey() {
    const q = nextQuestion();
    return JSON.stringify([snapshot?.enabled, snapshot?.available, mode, paused, q?.id, q?.count,
      snapshot?.groups.map(g => [g.id,g.name,g.status,g.count,g.review_after])]);
  }
  async function refresh(force = false) {
    if (pending) { if (!force) return; await pending; }
    if ((!panel.isConnected && !force) || (busy && !force)) return;
    pending = (async () => { try {
      snapshot = await rpc("people_snapshot");
      updateStatus();
      const key = questionKey();
      // Polling must not steal focus or discard an in-progress edit.
      const editing = panel.contains(document.activeElement);
      if (force || (mode !== "editor" && key !== signature && !editing)) {
        const q = nextQuestion();
        if (mode === "game" && q && !q.thumbnails?.length) {
          const reply = await rpc("people_faces", { group: q.id, offset: 0 });
          q.thumbnails = reply.faces.slice(0, 4).map(f => f.thumb);
        }
        signature = key;
        render();
      }
    } catch (e) {
      status.textContent = String(e);
    } })();
    try { await pending; } finally { pending = null; }
  }
  async function action(fn) {
    if (busy) return;
    busy = true;
    panel.setAttribute("aria-busy", "true");
    for (const b of panel.querySelectorAll("button")) b.disabled = true;
    let error = null;
    try { await fn(); await refresh(true); }
    catch (e) { error = String(e); }
    finally {
      busy = false;
      panel.removeAttribute("aria-busy");
      for (const b of panel.querySelectorAll("button")) b.disabled = false;
      if (error) status.textContent = error;
    }
  }
  async function consent(on, erase = false) {
    if (on && !window.confirm("Enable local face grouping for your selected media folders? Only enable this for media you have permission to process.")) return;
    if (erase && !window.confirm("Delete all locally stored People names, face crops, embeddings and group assignments? Your original files and ordinary search index will remain.")) return;
    await invoke("people_consent", { enabled: on, erase });
    mode = "game"; groupId = null; draft = ""; faces = []; selected.clear();
  }
  async function finishQuestion(group, op, extra = {}) {
    await rpc(op, { group: group.id, ...extra });
    if (op !== "people_snooze") { answered++; reviewed += group.count; } draft = "";
  }
  async function openEditor(id, page = 0) {
    groupId = id; offset = Math.max(0,page);
    const reply = await rpc("people_faces", { group: id, offset });
    faces = reply.faces;
    selected = new Set();
    mode = "editor";
  }
  function render() {
    content.replaceChildren();
    if (!snapshot) return;
    if (!snapshot.enabled) {
      content.append(el("p", "Group faces from the photos and video frames in your chosen folders. Give each group a name once; correct mistakes in Manage People. Everything stays on this computer. Stranger groups remain separate and do not return to your review queue."));
      if (snapshot.available) content.append(row(button("Enable People Search", () => consent(true), true),
        button("Delete stored People data", () => consent(false, true))));
      return;
    }
    content.append(row(
      button("People Game", async () => { mode = "game"; draft = ""; }),
      button("Manage People", async () => { mode = "manage"; }),
      button("Pause People", () => consent(false)),
      button("Delete People data", () => consent(false, true))));
    if (mode === "game") {
      content.append(el("p", "Session: " + answered + " answers · " + reviewed + " observations reviewed", "people-status"));
      if (paused) {
        content.append(button("Resume session", async () => { paused = false; skipped.clear(); }, true));
        return;
      }
      const g = nextQuestion();
      if (!g) {
        content.append(el("p", snapshot.phase === "faces" || snapshot.phase === "clustering"
          ? "Questions will appear when groups are ready. You can continue searching while indexing."
          : "No unanswered groups in this session. New files can add more questions."));
        content.append(button("Finish session", async () => { paused = true; }));
        return;
      }
      content.append(el("h3", "Who is this?"),
        el("p", g.count + " observations in " + g.files + " unique files", "people-status"));
      const crops = el("div", null, "people-crops");
      for (const bytes of g.thumbnails) crops.append(img(bytes));
      content.append(crops);
      const input = el("input");
      input.type = "text"; input.maxLength = 128; input.placeholder = "Enter a name"; input.value = draft;
      input.setAttribute("aria-label", "Person name");
      input.oninput = () => { draft = input.value; };
      const save = () => finishQuestion(g, "people_label", { name: draft.trim(), status: "named" });
      input.addEventListener("keydown", e => { if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); action(save); } });
      content.append(row(input, button("Name group", save, true)));
      const target = targets(g.id, false);
      content.append(row(target, button("Same person", async () => {
        if (!target.value) throw Error("Choose an existing person.");
        await finishQuestion(g, "people_merge", { target: Number(target.value) });
      })));
      content.append(row(
        button("Stranger", () => finishQuestion(g, "people_label", { status: "ignored" })),
        button("Skip this session", async () => { skipped.add(g.id); draft = ""; }),
        button("Later (24h)", () => finishQuestion(g, "people_snooze")),
        button("Edit faces", () => openEditor(g.id)),
        button("Finish session", async () => { paused = true; })));
    } else if (mode === "manage") {
      const toggle = el("input"); toggle.type = "checkbox"; toggle.checked = showStrangers;
      toggle.onchange = () => { showStrangers = toggle.checked; render(); };
      const show = el("label", "Show strangers "); show.append(toggle);
      content.append(row(el("h3", "Manage People"), show));
      for (const g of snapshot.groups) {
        if (g.status === "ignored" && !showStrangers) continue;
        const line = el("div", null, "people-group");
        line.append(el("span", label(g) + " · " + g.count + " faces / " + g.files + " files"),
          button("Edit", () => openEditor(g.id)));
        if (g.status === "named") line.append(button("Find", async () => setQuery(g.name)));
        content.append(line);
      }
    } else {
      const g = getGroup(groupId);
      if (!g) {
        content.append(el("p", "This group has changed or no longer exists."),
          button("Back to Manage People", async () => { mode = "manage"; }));
        return;
      }
      content.append(row(button("Back", async () => { mode = "manage"; }),
        el("h3", label(g))));
      const name = el("input"); name.value = g.name || ""; name.maxLength = 128;
      name.placeholder = "Name"; name.setAttribute("aria-label", "Group name");
      content.append(row(name, button("Save name", () => rpc("people_label", { group: g.id, name: name.value, status: "named" }), true),
        button("Stranger", () => rpc("people_label", { group: g.id, status: "ignored" })),
        button("Return to queue", () => rpc("people_label", { group: g.id, status: "unknown" }))));
      const grid = el("div", null, "people-editor-grid");
      for (const face of faces) {
        const card = el("div", null, "people-observation");
        const choose = el("input"); choose.type = "checkbox"; choose.checked = selected.has(face.id);
        choose.setAttribute("aria-label", "Select observation " + face.id);
        choose.onchange = () => choose.checked ? selected.add(face.id) : selected.delete(face.id);
        const box = el("label"); box.append(choose, img(face.thumb));
        const filename = face.path.split(/[\\/]/).pop();
        card.append(box, el("span", filename + (face.time != null ? " · " + Math.floor(face.time) + "s" : "")),
          button("Open", () => invoke("open_path", { path: face.path, seconds: face.time })));
        grid.append(card);
      }
      content.append(grid, row(
        button("Previous", () => openEditor(g.id, Math.max(0,offset - 60))),
        el("span", "Page " + (offset / 60 + 1)),
        button("Next", async () => { if (faces.length === 60) await openEditor(g.id, offset + 60); })));
      const target = targets(g.id);
      const move = async (targetId) => {
        if (!selected.size) throw Error("Select at least one observation.");
        await rpc("people_move", { group: g.id, faces: Array.from(selected), target: targetId });
        await openEditor(g.id, 0).catch(() => { mode = "manage"; });
      };
      content.append(row(target,
        button("Move selected", async () => {
          if (!target.value) throw Error("Choose a destination.");
          await move(Number(target.value));
        }),
        button("Split selected", () => move(null)),
        button("Merge entire group", async () => {
          if (!target.value) throw Error("Choose a destination.");
          if (!window.confirm("Merge this entire group into the selected group?")) return;
          await rpc("people_merge", { group: g.id, target: Number(target.value) });
          mode = "manage";
        })));
    }
  }
  // The main home may be recreated by existing shell events; reuse this node
  // so an in-progress session does not get reset.
  window.peoplePanel = () => {
    setTimeout(() => refresh(), 0);
    return panel;
  };
  setInterval(() => { if (panel.isConnected) refresh(); }, 4000);
})();
