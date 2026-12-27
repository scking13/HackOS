# Setting Up Your Live GitHub Pages Package Repo for HackOS 95

HackOS already defaults `hpkg` to:

```text
https://scking13.github.io/HackOS
```

Once you do the 3 one-time steps below, your ThinkPad X41 Tablet can run `hpkg update` and `hpkg install <app>` straight from the public internet over HTTPS — with **zero local servers** running.

---

## Step 1 — Create the GitHub Repository (1 minute)
1. Go to **https://github.com/new** while signed in as **`scking13`**.
2. Set **Repository name** to: `HackOS` *(or if you pick another name, update `str_pkg_def_repo` in `src/kernel/pkg.asm` or run `hpkg repo https://scking13.github.io/<name>` on HackOS)*.
3. Set visibility to **Public** *(GitHub Pages is free on public repos)*.
4. Leave **"Add a README"**, **.gitignore**, and **license** **unchecked**.
5. Click **Create repository**.

---

## Step 2 — Push Your Code from Windows PowerShell
Run these commands inside `C:\Users\scott\Desktop\Gemini\HackOS`:

```powershell
git add -A
git commit -m "v0.18.1: hpkg, HackABI v1, hacklibc, life95, GitHub Pages repo"
git remote add origin https://github.com/scking13/HackOS.git
git push -u origin main
```

> If Git asks to sign in, your browser will pop up via Git Credential Manager (`credential.helper=manager` is already configured on your PC).

---

## Step 3 — Turn On GitHub Pages (30 seconds)
1. On GitHub, open your `HackOS` repo and click **Settings** → **Pages** (left sidebar).
2. Under **Build and deployment → Source**, change the dropdown from *"Deploy from a branch"* to **`GitHub Actions`**.
3. Click the **Actions** tab → select **Publish HackOS Package Repository** → click **Run workflow** (if it hasn't started automatically from your push).

In ~25 seconds, GitHub's Linux runner will:
- Install `nasm` and `gcc-multilib`
- Compile all ASM packages (`abi_bench`, `snake`, `hackcalc`) **and** the 100% C package (`life95`)
- Generate `repo.txt` and `index.html`
- Publish them live to **`https://scking13.github.io/HackOS/`**

You can open `https://scking13.github.io/HackOS/` in any browser to verify the package catalog is live!

---

## Step 4 — Install on Your ThinkPad X41 Tablet
Open **Terminal** on HackOS and run:

```text
hpkg update
hpkg search
hpkg install life95
hpkg install snake
hpkg install hackcalc
hpkg install abi_bench
```

* Run CLI apps directly: `abi_bench`
* Launch GUI apps from **Start → Packages**, or type `life95` / `snake` / `hackcalc` in Terminal.

---

## Adding New Packages Later (Declarative Ports Pipeline)
HackOS uses an automated `packages/*/pkg.json` recipe engine (`tools/build_repo.py` + `tools/import_pkg.py`):

1. **Scaffold a recipe** from an upstream archive or single file:
   ```powershell
   python tools/import_pkg.py <name> <upstream-url> --type cli --license MIT --summary "Short description"
   ```
   This downloads the upstream file into `build/upstream_cache/`, computes its SHA-256, and writes `packages/<name>/pkg.json`.
2. **Test locally on Windows** (freestanding `-nostdinc -nostdlib` host DLL build & mock `HackABI v1` runtime check):
   ```powershell
   python tools/build_repo.py --host-test --update-sha --only <name>
   python tools/test_packages_host.py
   ```
3. **Push to GitHub** (`git add` → `git commit` → `git push`). GitHub Actions automatically caches `build/upstream_cache`, builds all 17 `.hpk` packages (`abi_bench`, `bc`, `chess`, `diff`, `doom`, `grep`, `hackcalc`, `imgview`, `life95`, `lua`, `nes`, `peanutgb`, `snake`, `sqlite`, `tcc`, `unzip`, `xxd`), and republishes `https://scking13.github.io/HackOS/` with zero HackOS reflashing needed!
