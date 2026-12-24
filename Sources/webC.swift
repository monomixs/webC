// webC: a full-screen web app shell. Requires iOS 26 or later.
import SwiftUI
import WebKit
import Photos
import UniformTypeIdentifiers

@main
struct WebCApp: App {
    init() {
        UIApplication.shared.applicationSupportsShakeToEdit = false
        let files = FileManager.default
        for folder in [Vault.folder, URL.temporaryDirectory] {
            for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if folder == URL.temporaryDirectory || size > 100_000_000 { try? files.removeItem(at: file) }
            }
        }
    }
    var body: some Scene { WindowGroup { RootView() } }
}

// MARK: - Shake
extension Notification.Name { static let shake = Notification.Name("shake") }

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .shake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

// MARK: - Screens
struct RootView: View {
    @State private var current: Browser?
    @State private var cache: [UUID: Browser] = [:]   // keeps each site where you left it
    @State private var barScheme: ColorScheme?

    var body: some View {
        ZStack {
            if let current {
                BrowserScreen(browser: current, scheme: $barScheme)
                    .id(ObjectIdentifier(current))
                    .transition(.opacity)
            } else {
                home
            }
        }
        .preferredColorScheme(current == nil ? nil : barScheme)   // clock color
        .onReceive(NotificationCenter.default.publisher(for: .shake)) { _ in
            guard current != nil else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            current?.webView.endEditing(true)
            withAnimation { current = nil }
        }
    }

    private var home: some View {
        HomeView(open: { site in
            guard let url = URL(string: site.url) else { return }
            let browser = cache[site.id] ?? Browser(url: url)
            cache[site.id] = browser
            withAnimation { current = browser }
        }, forget: { id in
            if let id { cache.removeValue(forKey: id)?.close() }
            else { cache.values.forEach { $0.close() }; cache.removeAll() }
        })
    }
}

// MARK: - Home
struct Site: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var url: String
    var pinned = false
    var host: String { URL(string: url)?.host() ?? url }
}

func webAddress(_ input: String) -> String? {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.contains("://") { text = "https://" + text }
    guard let url = URL(string: text), let host = url.host(),
          host.contains(".") || host == "localhost" else { return nil }
    return url.absoluteString
}

struct HomeView: View {
    let open: (Site) -> Void
    let forget: (UUID?) -> Void
    @AppStorage("library") private var library = Data()
    @AppStorage("sites") private var oldSites = ""   // list from the first version
    @State private var input = ""
    @State private var editing: Site?
    @State private var confirmClear = false
    @State private var importing = false
    @State private var moving = false
    @State private var exportFile: URL?
    @State private var note: String?

    private var sites: [Site] { (try? JSONDecoder().decode([Site].self, from: library)) ?? [] }
    private func save(_ list: [Site]) { library = (try? JSONEncoder().encode(list)) ?? library }

    var body: some View {
        NavigationStack {
            List {
                section("Pinned", pinned: true)
                section("Sites", pinned: false)
            }
            .overlay {
                if sites.isEmpty {
                    ContentUnavailableView("No sites yet", systemImage: "globe",
                        description: Text("Type an address below to add your first one."))
                }
            }
            .navigationTitle("webC")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton().disabled(sites.isEmpty) }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Export backup", systemImage: "square.and.arrow.up", action: exportBackup)
                        Button("Import backup", systemImage: "square.and.arrow.down") { importing = true }
                        Button("Clear cache", systemImage: "internaldrive") {
                            WKWebsiteDataStore.default().removeData(
                                ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache],
                                modifiedSince: .distantPast) { note = "Cache cleared. You stay signed in." }
                        }
                        Button("Clear cookies and site data", systemImage: "trash", role: .destructive) {
                            confirmClear = true
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { addBar }
            .alert("Clear all cookies and site data?", isPresented: $confirmClear) {
                Button("Clear", role: .destructive) {
                    forget(nil)
                    Vault.clear()
                    WKWebsiteDataStore.default().removeData(
                        ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("You will be signed out of your sites. Your list stays.") }
            .fileMover(isPresented: $moving, file: exportFile) { _ in }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: importBackup)
            .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
                Button("OK") {}
            }
            .sheet(item: $editing) { site in
                EditSite(site: site) { changed in
                    if changed.url != site.url { forget(site.id) }
                    save(sites.map { $0.id == changed.id ? changed : $0 })
                }
            }
        }
        .onAppear {
            guard !oldSites.isEmpty else { return }
            save(sites + oldSites.split(separator: "\n").map {
                Site(name: URL(string: String($0))?.host() ?? String($0), url: String($0))
            })
            oldSites = ""
        }
    }

    private func exportBackup() {
        do {
            let file = URL.temporaryDirectory.appending(path: "webC-backup.json")
            try JSONEncoder().encode(Backup(sites: library, vault: Vault.all())).write(to: file)
            exportFile = file
            moving = true
        } catch { note = "Export failed: \(error.localizedDescription)" }
    }

    private func importBackup(_ result: Result<URL, Error>) {
        do {
            let file = try result.get()
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            let backup = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: file))
            forget(nil)
            // empty the live storage so each site restores from the backup on its next visit
            WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeIndexedDBDatabases],
                modifiedSince: .distantPast) {
                do {
                    try Vault.replace(with: backup.vault)
                    library = backup.sites
                    note = "Backup imported."
                } catch { note = "Import failed: \(error.localizedDescription)" }
            }
        } catch { note = "Import failed: \(error.localizedDescription)" }
    }

    @ViewBuilder private func section(_ title: String, pinned: Bool) -> some View {
        let group = sites.filter { $0.pinned == pinned }
        if !group.isEmpty {
            Section(title) {
                ForEach(group) { row($0) }
                    .onMove { from, to in
                        var moved = group
                        moved.move(fromOffsets: from, toOffset: to)
                        let rest = sites.filter { $0.pinned != pinned }
                        save(pinned ? moved + rest : rest + moved)
                    }
                    .onDelete { offsets in offsets.map { group[$0] }.forEach(delete) }
            }
        }
    }

    private func row(_ site: Site) -> some View {
        Button { open(site) } label: {
            HStack(spacing: 14) {
                AsyncImage(url: URL(string: "https://\(site.host)/apple-touch-icon.png")) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Text(site.name.prefix(1).uppercased())
                        .font(.title2.bold()).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.accentColor.gradient)
                }
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading) {
                    Text(site.name).font(.headline).foregroundStyle(.primary)
                    Text(site.host).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { delete(site) }
            Button("Edit", systemImage: "pencil") { editing = site }.tint(.orange)
        }
        .swipeActions(edge: .leading) { pinButton(site).tint(.blue) }
        .contextMenu {
            pinButton(site)
            Button("Edit", systemImage: "pencil") { editing = site }
            Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.string = site.url }
            if let url = URL(string: site.url) { ShareLink(item: url) }
            Button("Open fresh", systemImage: "arrow.clockwise") { forget(site.id); open(site) }
            Button("Delete", systemImage: "trash", role: .destructive) { delete(site) }
        }
    }

    private func pinButton(_ site: Site) -> some View {
        Button(site.pinned ? "Unpin" : "Pin", systemImage: site.pinned ? "pin.slash" : "pin") {
            var list = sites
            if let i = list.firstIndex(of: site) { list[i].pinned.toggle() }
            save(list)
        }
    }

    private func delete(_ site: Site) {
        forget(site.id)
        save(sites.filter { $0.id != site.id })
    }

    private var addBar: some View {
        HStack {
            TextField("Enter a website", text: $input)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(add)
                .padding(.horizontal, 20)
                .frame(height: 52)
                .glassEffect(.regular.interactive(), in: .capsule)
            Button(action: add) { Image(systemName: "arrow.right").frame(width: 28, height: 36) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(webAddress(input) == nil)
                .accessibilityLabel("Open website")
        }
        .padding()
    }

    private func add() {
        guard let url = webAddress(input) else { return }
        let site = sites.first { $0.url == url }
            ?? Site(name: URL(string: url)?.host()?.replacingOccurrences(of: "www.", with: "") ?? url, url: url)
        if !sites.contains(site) { save(sites + [site]) }
        input = ""
        open(site)
    }
}

struct EditSite: View {
    @State var site: Site
    let done: (Site) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Name", text: $site.name) }
                Section("Address") {
                    TextField("Address", text: $site.url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Edit site")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let url = webAddress(site.url) else { return }
                        site.url = url
                        done(site)
                        dismiss()
                    }
                    .disabled(site.name.isEmpty || webAddress(site.url) == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct BrowserScreen: View {
    @ObservedObject var browser: Browser
    @Binding var scheme: ColorScheme?

    var body: some View {
        WebContainer(webView: browser.webView)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
            .background(Color(browser.bar).ignoresSafeArea())
            .overlay {
                if let image = browser.picked { ImageMenu(browser: browser, image: image) }
            }
            .animation(.spring(duration: 0.3), value: browser.picked?.name)
            .onDisappear { browser.picked = nil }
            .onReceive(browser.$bar) { color in
                var white: CGFloat = 0
                color.resolvedColor(with: .current).getWhite(&white, alpha: nil)
                scheme = white < 0.5 ? .dark : .light
            }
    }
}

// MARK: - Image menu
struct PickedImage {
    let data: Data
    let name: String
}

nonisolated func addToLibrary(_ data: Data) async throws {
    try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
    }
}

struct ImageMenu: View {
    let browser: Browser
    let image: PickedImage

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
                .onTapGesture { browser.picked = nil }
            VStack(spacing: 16) {
                if let preview = UIImage(data: image.data) {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: 20))
                        .frame(maxHeight: 340)
                }
                VStack(spacing: 0) {
                    if UIImage(data: image.data) != nil {
                        item("Save to Photos", "photo.badge.plus") { browser.saveToPhotos(image) }
                        Divider()
                    }
                    item("Download to Files", "arrow.down.circle") { browser.saveToFiles(image) }
                    Divider()
                    item("Share", "square.and.arrow.up") { browser.share(image) }
                    if let preview = UIImage(data: image.data) {
                        Divider()
                        item("Copy", "doc.on.doc") { UIPasteboard.general.image = preview }
                    }
                }
                .frame(width: 260)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))
            }
            .padding(24)
        }
        .transition(.opacity)
    }

    private func item(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button {
            browser.picked = nil
            action()
        } label: {
            HStack { Text(title); Spacer(); Image(systemName: icon) }
                .padding(.horizontal, 22)
                .frame(height: 50)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct WebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

// MARK: - Web view without the bar above the keyboard
final class BarlessWebView: WKWebView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // the site keeps seeing the phone's real light/dark setting
        if let window { overrideUserInterfaceStyle = window.screen.traitCollection.userInterfaceStyle }
        guard let content = scrollView.subviews.first(where: {
            String(describing: type(of: $0)).hasPrefix("WKContent")
        }) else { return }
        let name = "BarlessContentView"
        if let cls = NSClassFromString(name) { object_setClass(content, cls); return }
        guard let base = object_getClass(content),
              let sub = objc_allocateClassPair(base, name, 0) else { return }
        let block: @convention(block) (AnyObject) -> UIView? = { _ in nil }
        class_addMethod(sub, #selector(getter: UIResponder.inputAccessoryView),
                        imp_implementationWithBlock(block), "@@:")
        objc_registerClassPair(sub)
        object_setClass(content, sub)
    }
}

// MARK: - Chrome-like defaults. :where() lets each site's own CSS win.
let injected = """
(() => {
// still ask WebKit for real persistence, but tell the site yes
if (window.StorageManager) {
  const ask = StorageManager.prototype.persist;
  StorageManager.prototype.persist = async function () { try { await ask.call(this); } catch (e) {} return true; };
  StorageManager.prototype.persisted = async () => true;
}
const s = document.createElement('style');
s.textContent = `
:where(html){--wc-btn:#efefef;--wc-field:#fff;--wc-text:#000;--wc-line:#767676}
:where(html[data-wc-dark]){--wc-btn:#6b6b6b;--wc-field:#3b3b3b;--wc-text:#fff;--wc-line:#858585;color-scheme:dark}
:where(html){-webkit-tap-highlight-color:rgba(0,0,0,.1);-webkit-text-size-adjust:100%}
:where(a,button,img){-webkit-touch-callout:none}
:where(button,input[type=button],input[type=submit],input[type=reset]){
 -webkit-appearance:none;background:var(--wc-btn);color:var(--wc-text);border:1px solid var(--wc-line);border-radius:4px;padding:2px 6px}
:where(input:not([type]),input[type=text],input[type=email],input[type=password],input[type=search],input[type=number],input[type=tel],input[type=url],textarea,select){
 -webkit-appearance:none;background:var(--wc-field);color:var(--wc-text);border:1px solid var(--wc-line);border-radius:4px;padding:2px 4px}
:where(select){padding-right:20px;background:var(--wc-field) url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' fill='none' stroke='white' stroke-width='1.5'/%3E%3C/svg%3E") no-repeat right 6px center}
:where(input[type=checkbox],input[type=radio]){
 -webkit-appearance:none;width:13px;height:13px;border:1px solid var(--wc-line);border-radius:2px;background:var(--wc-field);vertical-align:middle}
:where(input[type=radio]){border-radius:50%}
:where(input[type=checkbox]:checked){background:#0075ff;border-color:#0075ff;box-shadow:inset 0 0 0 2px var(--wc-field)}
:where(input[type=radio]:checked){border:4px solid #0075ff}
:where(html:not([data-wc-dark]) select){background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' fill='none' stroke='black' stroke-width='1.5'/%3E%3C/svg%3E")}
`;
document.documentElement.prepend(s);
const rgb = c => { const v = (c.match(/[\\d.]+/g) || []).map(Number); return v.length > 2 && v[3] !== 0 ? v : null; };
const lum = v => .299 * v[0] + .587 * v[1] + .114 * v[2];
const bgOf = e => { for (; e; e = e.parentElement) { const v = rgb(getComputedStyle(e).backgroundColor); if (v) return v; } return null; };
let last = '';
function theme() {
  if (!document.body) return;
  const bg = bgOf(document.body);
  const fg = rgb(getComputedStyle(document.body).color);
  const dark = bg ? lum(bg) < 128 : !!fg && lum(fg) > 128;
  document.documentElement.toggleAttribute('data-wc-dark', dark);
  if (window !== top) return;
  const t = bgOf(document.elementFromPoint(innerWidth / 2, 1)) || bg || (dark ? [0,0,0] : [255,255,255]);
  const msg = t.slice(0, 3).join(',');
  if (msg !== last) { last = msg; webkit.messageHandlers.bar.postMessage(msg); }
}
addEventListener('DOMContentLoaded', theme);
// press and hold on an image
const hold = document.createElement('style');
hold.textContent = 'img,canvas{-webkit-touch-callout:none!important;-webkit-user-select:none!important}';
document.documentElement.append(hold);
let timer, x, y, held = false;
const stop = () => clearTimeout(timer);
async function send(el) {
  try {
    let src = el.tagName === 'CANVAS' ? el.toDataURL() : el.currentSrc || el.src;
    if (src.startsWith('blob:')) {
      const blob = await (await fetch(src)).blob();
      src = await new Promise(done => { const r = new FileReader(); r.onload = () => done(r.result); r.readAsDataURL(blob); });
    }
    webkit.messageHandlers.image.postMessage(src);
  } catch (e) {}
}
addEventListener('touchstart', e => {
  stop(); held = false;
  if (e.touches.length !== 1) return;
  x = e.touches[0].clientX; y = e.touches[0].clientY;
  const el = [e.composedPath()[0], ...document.elementsFromPoint(x, y)]
    .find(n => n && (n.tagName === 'IMG' || n.tagName === 'CANVAS'));
  if (el) timer = setTimeout(() => { held = true; send(el); }, 450);
}, { capture: true, passive: true });
addEventListener('touchmove', e => {
  if (Math.hypot(e.touches[0].clientX - x, e.touches[0].clientY - y) > 10) stop();
}, { capture: true, passive: true });
addEventListener('touchend', e => { stop(); if (held && e.cancelable) e.preventDefault(); }, { capture: true, passive: false });
addEventListener('touchcancel', stop, true);
addEventListener('load', theme);
setInterval(theme, 500);
addEventListener('DOMContentLoaded', () => {
  let m = document.querySelector('meta[name=viewport]');
  if (!m) { m = document.createElement('meta'); m.name = 'viewport';
    m.content = 'width=device-width,initial-scale=1'; document.head.append(m); }
  m.content += ',maximum-scale=1,user-scalable=no';
});
})();
"""

// MARK: - Storage backup (a second copy of localStorage and IndexedDB inside the app)
let vaultJS = #"""
const MARK = '__wc_ok', send = m => webkit.messageHandlers.vault.postMessage(m);
let ls; try { ls = localStorage; ls.length; } catch (e) { return; }
if (location.origin === 'null') return;
const wiped = ls.getItem(MARK) === null;
// localStorage is put back before the site's own scripts run
if (wiped) for (const [k, v] of Object.entries(saved[location.origin] || {})) ls.setItem(k, v);
const clear = Storage.prototype.clear;
Storage.prototype.clear = function () { clear.call(this); if (this === ls) ls.setItem(MARK, '1'); };

const wait = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
const b64 = blob => new Promise(ok => { const r = new FileReader(); r.onload = () => ok(r.result.split(',')[1] || ''); r.readAsDataURL(blob); });
const bytes = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
async function enc(v) {
  if (v && (v.size > 1e6 || v.byteLength > 1e6)) throw new Error('too big');
  if (v === undefined) return { $: 'u' };
  if (typeof v === 'bigint') return { $: 'n', v: String(v) };
  if (typeof v === 'number' && !Number.isFinite(v)) return { $: 'f', v: String(v) };
  if (v === null || typeof v !== 'object') return v;
  const all = a => Promise.all(a.map(enc));
  if (v instanceof Blob) return { $: 'blob', t: v.type, v: await b64(v) };
  if (v instanceof ArrayBuffer) return { $: 'buf', v: await b64(new Blob([v])) };
  if (ArrayBuffer.isView(v)) return { $: 'view', c: v.constructor.name, v: await b64(new Blob([v])) };
  if (v instanceof Date) return { $: 'date', v: v.getTime() };
  if (v instanceof Map) return { $: 'map', v: await all([...v]) };
  if (v instanceof Set) return { $: 'set', v: await all([...v]) };
  if (Array.isArray(v)) return all(v);
  const p = Object.getPrototypeOf(v);
  if (p !== Object.prototype && p !== null) throw new Error('cannot copy');
  return { $: 'o', v: await all(Object.entries(v)) };
}
function dec(v) {
  if (v === null || typeof v !== 'object') return v;
  if (Array.isArray(v)) return v.map(dec);
  switch (v.$) {
    case 'u': return undefined;
    case 'n': return BigInt(v.v);
    case 'f': return Number(v.v);
    case 'blob': return new Blob([bytes(v.v)], { type: v.t });
    case 'buf': return bytes(v.v).buffer;
    case 'view': return new globalThis[v.c](bytes(v.v).buffer);
    case 'date': return new Date(v.v);
    case 'map': return new Map(dec(v.v));
    case 'set': return new Set(dec(v.v));
    default: return Object.fromEntries(dec(v.v));
  }
}
let dirty = true, last = '', busy = false, ready = !wiped;
for (const [proto, names] of [[self.IDBObjectStore, ['put', 'add', 'delete', 'clear']], [self.IDBCursor, ['update', 'delete']]])
  for (const n of proto ? names : []) {
    const real = proto.prototype[n];
    proto.prototype[n] = function (...a) { dirty = true; return real.apply(this, a); };
  }
let dbCache = [];
async function readAll() {
  const out = [];
  let budget = 5e7;   // about 50 MB of database per site
  for (const { name } of await indexedDB.databases()) {
    const db = await wait(indexedDB.open(name)), stores = [];
    for (const s of db.objectStoreNames) {
      const st = db.transaction(s).objectStore(s);
      const info = { name: s, keyPath: st.keyPath, autoIncrement: st.autoIncrement,
        indexes: [...st.indexNames].map(i => { const x = st.index(i); return { name: i, keyPath: x.keyPath, unique: x.unique, multiEntry: x.multiEntry }; }) };
      const [keys, values] = await Promise.all([wait(st.getAllKeys()), wait(st.getAll())]);
      info.records = [];
      for (let i = 0; i < keys.length; i++) try {
        const record = [await enc(keys[i]), await enc(values[i])], size = JSON.stringify(record).length;
        if (size <= 1e6 && size <= budget) { info.records.push(record); budget -= size; }
      } catch (e) {}
      stores.push(info);
    }
    out.push({ name, version: db.version, stores });
    db.close();
  }
  return out;
}
async function backup() {
  if (busy || !ready) return;
  busy = true;
  try {
    const data = {};
    for (let i = 0; i < ls.length; i++) { const k = ls.key(i); if (k !== MARK) data[k] = ls.getItem(k); }
    if (dirty && self.indexedDB && indexedDB.databases) {
      dirty = false;
      try {
        dbCache = await Promise.race([readAll(), new Promise((ok, no) => setTimeout(no, 10000))]);
      } catch (e) {
        dirty = true;
        // keep the databases from the earlier backup
        if (!last) dbCache = JSON.parse(await send({ load: true }) || '{"db":[]}').db;
      }
    }
    const text = JSON.stringify({ ls: data, db: dbCache });
    if (text !== last && (last || dbCache.length || Object.keys(data).length)) { await send({ save: text }); last = text; }
  } catch (e) { dirty = true; }
  busy = false;
}
async function restore() {
  const text = await send({ load: true });
  let added = false;
  for (const d of text ? JSON.parse(text).db : []) {
    const open = indexedDB.open(d.name);
    open.onupgradeneeded = () => {
      for (const s of d.stores) {
        const st = open.result.createObjectStore(s.name, { keyPath: s.keyPath, autoIncrement: s.autoIncrement });
        for (const i of s.indexes) st.createIndex(i.name, i.keyPath, { unique: i.unique, multiEntry: i.multiEntry });
      }
    };
    let db = await wait(open);
    // keep the site's version number so it does not try to upgrade again
    if (db.version < d.version) {
      db.close();
      const up = indexedDB.open(d.name, d.version);
      db = await wait(up);
    }
    for (const s of d.stores) {
      if (!db.objectStoreNames.contains(s.name) || !s.records.length) continue;
      const tx = db.transaction(s.name, 'readwrite'), st = tx.objectStore(s.name);
      for (const [k, v] of s.records) st.keyPath === null ? st.put(dec(v), dec(k)) : st.put(dec(v));
      await new Promise((ok, no) => { tx.oncomplete = ok; tx.onerror = tx.onabort = no; });
      added = true;
    }
    db.close();
  }
  ls.setItem(MARK, '1');
  ready = true;
  if (added) location.reload();   // let the site read the restored data
}
if (wiped) restore().catch(() => {});
setInterval(backup, 5000);
addEventListener('visibilitychange', backup);
"""#

struct Backup: Codable {
    var sites: Data
    var vault: [String: String]
}

final class Vault: NSObject, WKScriptMessageHandlerWithReply {
    static var folder: URL {
        let url = URL.applicationSupportDirectory.appending(path: "vault")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func all() -> [String: String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return Dictionary(uniqueKeysWithValues: names.compactMap { name in
            (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)).map { (name, $0) }
        })
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    static func replace(with files: [String: String]) throws {
        clear()
        for (name, text) in files where name.hasSuffix(".json") && !name.contains("/") {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
    }

    private static func fileName(_ origin: String) -> String {
        Data(origin.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_") + ".json"
    }

    static var script: String {
        var saved: [String: Any] = [:]
        for (name, text) in all() {
            let encoded = name.dropLast(5).replacingOccurrences(of: "_", with: "/")
            guard let data = Data(base64Encoded: encoded), let origin = String(data: data, encoding: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { continue }
            saved[origin] = json["ls"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: saved)) ?? Data("{}".utf8)
        return "(() => {\nconst saved = \(String(decoding: data, as: UTF8.self));\n\(vaultJS)\n})();"
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        // the file is chosen by the frame's real origin, never by what the page says
        let o = message.frameInfo.securityOrigin
        let origin = "\(o.`protocol`)://\(o.host)" + (o.port == 0 ? "" : ":\(o.port)")
        let file = Vault.folder.appending(path: Vault.fileName(origin))
        let body = message.body as? [String: Any]
        if let text = body?["save"] as? String {
            do { try text.write(to: file, atomically: true, encoding: .utf8) }
            catch { return (nil, error.localizedDescription) }
            return (nil, nil)
        }
        return (try? String(contentsOf: file, encoding: .utf8), nil)
    }
}

// MARK: - Browser: navigation, popups, dialogs, downloads
@MainActor
final class Browser: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let webView: WKWebView
    @Published var bar = UIColor.systemBackground
    @Published var picked: PickedImage?
    private var files: [ObjectIdentifier: URL] = [:]

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.userContentController.addUserScript(
            WKUserScript(source: injected, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: Vault.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addScriptMessageHandler(Vault(), contentWorld: .page, name: "vault")
        webView = BarlessWebView(frame: .zero, configuration: config)
        super.init()
        webView.configuration.userContentController.add(self, name: "bar")
        webView.configuration.userContentController.add(self, name: "image")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        webView.scrollView.keyboardDismissMode = .interactive
        webView.load(URLRequest(url: url))
    }

    func close() {   // stops an old page from writing backups
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "image" {
            if let source = message.body as? String, let url = URL(string: source) {
                Task { await pick(url) }
            }
            return
        }
        let v = (message.body as? String)?.split(separator: ",").compactMap { Double($0) } ?? []
        guard v.count == 3 else { return }
        bar = UIColor(red: v[0] / 255, green: v[1] / 255, blue: v[2] / 255, alpha: 1)
    }

    private func pick(_ url: URL) async {
        var request = URLRequest(url: url)
        if let host = url.host() {
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                .filter { cookie in
                    let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                    return host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix(cookie.domain))
                }
                .filter { !$0.isSecure || url.scheme == "https" }
            request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies)
            request.setValue(webView.url?.absoluteString, forHTTPHeaderField: "Referer")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 { throw URLError(.badServerResponse) }
            let ext = UTType(mimeType: response.mimeType ?? "")?.preferredFilenameExtension ?? "png"
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            webView.endEditing(true)
            picked = PickedImage(data: data, name: "image-\(Int(Date().timeIntervalSince1970)).\(ext)")
        } catch {
            showError("Can’t get image", error.localizedDescription)
        }
    }

    private func write(_ image: PickedImage, to folder: URL) -> URL? {
        let file = folder.appending(path: image.name)
        do { try image.data.write(to: file); return file }
        catch { showError("Couldn’t save", error.localizedDescription); return nil }
    }

    func saveToFiles(_ image: PickedImage) {
        if write(image, to: .documentsDirectory) != nil { showError("Saved", "Find it in Files, under webC.") }
    }

    func saveToPhotos(_ image: PickedImage) {
        Task {
            do { try await addToLibrary(image.data); showError("Saved", "Added to Photos.") }
            catch { showError("Couldn’t save", "Allow webC to add photos in Settings.") }
        }
    }

    func share(_ image: PickedImage) {
        guard let file = write(image, to: .temporaryDirectory) else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = webView
        top?.present(sheet, animated: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        if let url = action.request.url,
           ["tel", "mailto", "sms", "facetime", "itms-apps"].contains(url.scheme ?? "") {
            await UIApplication.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let header = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return !response.canShowMIMEType || header.hasPrefix("attachment") ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let docs = URL.documentsDirectory
        var file = docs.appending(path: suggestedFilename)
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            file = docs.appending(path: "\(UUID().uuidString.prefix(6))-\(suggestedFilename)")
        }
        files[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = files.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = webView
        top?.present(sheet, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        showError("Download failed", error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        if code != NSURLErrorCancelled && code != 102 { showError("Can’t open page", error.localizedDescription) }
    }

    // target="_blank" links open in place
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        showError(frame.securityOrigin.host, message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let top else { return false }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            top.present(alert, animated: true)
        }
    }

    private var top: UIViewController? {
        var vc = webView.window?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    private func showError(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top?.present(alert, animated: true)
    }
}
