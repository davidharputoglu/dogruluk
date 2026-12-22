"""Mise a jour automatique et silencieuse de Doğruluk.

Chaque mode d'installation est mis a jour par le mecanisme adapte :

- Docker / Podman / Portainer : hors application (Watchtower ou podman auto-update).
- Windows installe : telecharge l'installeur de la derniere release GitHub et
  l'execute en mode silencieux (Inno Setup /VERYSILENT).
- Windows portable : telecharge l'archive portable et remplace les fichiers.
- Linux .deb / .rpm : telecharge le paquet correspondant et l'installe.
- Linux AppImage : telecharge la nouvelle AppImage et la remplace.
- Linux code source (/opt/dogruluk) : telecharge l'archive source et remplace
  les fichiers (l'environnement Python et les donnees sont conserves).

Le mecanisme est active par defaut (VDF_AUTO_UPDATE=0 pour le desactiver).
"""
from __future__ import annotations

import hashlib
import json
import logging
import os
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import threading
import time
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from .config import (AUTO_UPDATE, BASE_DIR, UPDATE_INTERVAL, UPDATE_REPO,
                     UPDATE_STARTUP_DELAY, VERSION)

log = logging.getLogger("dogruluk.updater")

APP_ROOT = Path(BASE_DIR)

# Dossiers/fichiers locaux a ne jamais ecraser lors d'une mise a jour.
KEEP_LOCAL = {"data", "exports", ".venv", ".git", "__pycache__", ".pytest_cache", "port.txt"}

_MODES_SANS_MAJ_APPLICATIVE = {"docker", "source-local"}

_state: dict[str, object] = {
    "enabled": AUTO_UPDATE,
    "mode": "",
    "current_version": VERSION,
    "latest_version": "",
    "last_check": "",
    "last_result": "",
    "last_error": "",
}

_started = False
_lock = threading.Lock()


# ---------------------------------------------------------------------------
# Versions et noms de fichiers
# ---------------------------------------------------------------------------
def version_key(version: str) -> tuple[int, int, int]:
    """Transforme 'v0.1.12' en (0, 1, 12) pour comparer les versions."""
    nums = [int(n) for n in re.findall(r"\d+", str(version))][:3]
    while len(nums) < 3:
        nums.append(0)
    return nums[0], nums[1], nums[2]


def is_newer(latest: str, current: str) -> bool:
    """Vrai si la version `latest` est plus recente que `current`."""
    if not latest:
        return False
    return version_key(latest) > version_key(current)


def arch_names(machine: str | None = None) -> dict[str, str] | None:
    """Correspondance architecture machine -> noms utilises dans la release."""
    m = (machine or platform.machine() or "").lower()
    if m in ("x86_64", "amd64"):
        return {"deb": "amd64", "rpm": "x86_64", "appimage": "x86_64"}
    if m in ("aarch64", "arm64"):
        return {"deb": "arm64", "rpm": "aarch64", "appimage": "aarch64"}
    if m in ("armv7l", "armv7", "armhf"):
        return {"deb": "armhf", "rpm": "armv7hl", "appimage": "armhf"}
    return None


def asset_for(mode: str, version: str, machine: str | None = None) -> str | None:
    """Nom du fichier de la release a telecharger pour ce mode."""
    if mode == "windows-installed":
        return f"dogruluk-{version}-setup.exe"
    if mode == "windows-portable":
        return f"dogruluk-{version}-windows-portable.zip"
    if mode == "linux-source":
        return f"dogruluk-{version}-source.tar.gz"
    arch = arch_names(machine)
    if arch is None:
        return None
    if mode == "deb":
        return f"dogruluk_{version}_{arch['deb']}.deb"
    if mode == "rpm":
        return f"dogruluk-{version}-{arch['rpm']}.rpm"
    if mode in ("appimage", "appimage-system"):
        return f"dogruluk-{version}-{arch['appimage']}.AppImage"
    return None


def safe_download_url(url: str, repo: str = UPDATE_REPO) -> bool:
    """N'accepte que les telechargements de releases du depot officiel."""
    if not isinstance(url, str):
        return False
    prefix = f"https://github.com/{repo}/releases/download/"
    return url.startswith(prefix) and ".." not in url


# ---------------------------------------------------------------------------
# Detection du mode d'installation
# ---------------------------------------------------------------------------
def _in_container() -> bool:
    flag = os.environ.get("VDF_IN_DOCKER", "").strip().lower()
    if flag in ("1", "true", "yes", "on"):
        return True
    return Path("/.dockerenv").exists() or Path("/run/.containerenv").exists()


def _run_quiet(args: list[str]) -> subprocess.CompletedProcess | None:
    try:
        return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True, timeout=15)
    except Exception:
        return None


def _dpkg_installed() -> bool:
    r = _run_quiet(["dpkg-query", "-W", "-f=${Status}", "dogruluk"])
    return bool(r and r.returncode == 0 and "install ok installed" in (r.stdout or ""))


def _rpm_installed() -> bool:
    r = _run_quiet(["rpm", "-q", "dogruluk"])
    return bool(r and r.returncode == 0)


def detect_mode() -> str:
    """Retourne le mode d'installation courant."""
    forced = os.environ.get("VDF_INSTALL_MODE", "").strip().lower()
    if forced:
        return forced
    if _in_container():
        return "docker"
    if os.name == "nt":
        if (APP_ROOT / "unins000.exe").exists():
            return "windows-installed"
        return "windows-portable"
    if os.environ.get("APPIMAGE"):
        return "appimage"
    if _dpkg_installed():
        return "deb"
    if _rpm_installed():
        return "rpm"
    if str(APP_ROOT) == "/opt/dogruluk":
        if (APP_ROOT / "squashfs-root").is_dir():
            return "appimage-system"
        return "linux-source"
    return "source-local"


# ---------------------------------------------------------------------------
# Acces a la derniere release GitHub
# ---------------------------------------------------------------------------
def release_api_url(repo: str = UPDATE_REPO) -> str:
    return f"https://api.github.com/repos/{repo}/releases/latest"


CHECKSUM_ASSET = "SHA256SUMS"


def normalize_sha256(value: object) -> str | None:
    """Retourne une empreinte SHA-256 hexadecimale en minuscules, ou None."""
    text = str(value or "").strip().lower()
    if text.startswith("sha256:"):
        text = text[len("sha256:"):]
    if len(text) == 64 and all(c in "0123456789abcdef" for c in text):
        return text
    return None


def sha256_file(path: Path) -> str:
    """Calcule l'empreinte SHA-256 d'un fichier."""
    digest = hashlib.sha256()
    with Path(path).open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_checksums(text: str) -> dict[str, str]:
    """Lit un fichier SHA256SUMS (format sha256sum) : nom -> empreinte."""
    result: dict[str, str] = {}
    for line in str(text or "").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest = normalize_sha256(parts[0])
        if not digest:
            continue
        name = Path(parts[1].strip().lstrip("*").strip()).name
        if name:
            result[name] = digest
    return result


def fetch_latest(repo: str = UPDATE_REPO, timeout: int = 20) -> dict:
    """Lit la derniere release publique : version, URL et empreintes des fichiers."""
    req = urllib.request.Request(
        release_api_url(repo),
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": f"Dogruluk/{VERSION}",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    tag = str(data.get("tag_name") or "").strip()
    version = tag.lstrip("vV")
    assets: dict[str, str] = {}
    digests: dict[str, str] = {}
    for a in data.get("assets") or []:
        name = a.get("name")
        url = a.get("browser_download_url")
        if name and url:
            assets[str(name)] = str(url)
            digest = normalize_sha256(a.get("digest"))
            if digest:
                digests[str(name)] = digest
    return {"version": version, "tag": tag, "assets": assets,
            "digests": digests, "url": data.get("html_url") or ""}


def fetch_checksums(release: dict, repo: str = UPDATE_REPO) -> dict[str, str]:
    """Telecharge le fichier SHA256SUMS de la release (petit fichier texte)."""
    url = (release.get("assets") or {}).get(CHECKSUM_ASSET)
    if not url or not safe_download_url(url, repo):
        return {}
    req = urllib.request.Request(url, headers={"User-Agent": f"Dogruluk/{VERSION}"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = resp.read(1024 * 1024 + 1)
    except Exception as exc:
        log.warning("Mise a jour : SHA256SUMS illisible : %s", exc)
        return {}
    if len(data) > 1024 * 1024:
        return {}
    return parse_checksums(data.decode("utf-8", errors="replace"))


def expected_sha256(release: dict, asset: str, repo: str = UPDATE_REPO) -> str | None:
    """Empreinte SHA-256 attendue : SHA256SUMS de la release, sinon digest API."""
    checksums = release.get("checksums")
    if checksums is None:
        checksums = fetch_checksums(release, repo)
        release["checksums"] = checksums
    digest = normalize_sha256(checksums.get(asset) if isinstance(checksums, dict) else None)
    if digest:
        return digest
    return normalize_sha256((release.get("digests") or {}).get(asset))


def _download_to_temp(url: str, filename: str, repo: str = UPDATE_REPO,
                      expected_sha256: str | None = None) -> Path:
    if not safe_download_url(url, repo):
        raise RuntimeError(f"URL de telechargement refusee : {url}")
    expected = normalize_sha256(expected_sha256)
    if not expected:
        raise RuntimeError(f"empreinte SHA-256 manquante pour {filename} : telechargement refuse")
    fd, tmp_name = tempfile.mkstemp(prefix="dogruluk-update-", suffix="-" + Path(filename).name)
    os.close(fd)
    path = Path(tmp_name)
    req = urllib.request.Request(url, headers={"User-Agent": f"Dogruluk/{VERSION}"})
    try:
        with urllib.request.urlopen(req, timeout=180) as resp, path.open("wb") as out:
            shutil.copyfileobj(resp, out)
        actual = sha256_file(path)
        if actual != expected:
            raise RuntimeError(f"empreinte SHA-256 incorrecte pour {filename}"
                               f" (attendu {expected}, obtenu {actual})")
    except Exception:
        path.unlink(missing_ok=True)
        raise
    return path


# ---------------------------------------------------------------------------
# Actions de mise a jour par mode
# ---------------------------------------------------------------------------
def _delayed_exit(code: int = 0, delay: float = 2.0) -> None:
    time.sleep(delay)
    os._exit(code)


def _copy_tree_over(src: Path, dst: Path) -> None:
    """Copie le contenu de src dans dst sans toucher aux donnees locales."""
    for item in src.iterdir():
        if item.name in KEEP_LOCAL:
            continue
        target = dst / item.name
        if item.is_dir():
            if target.exists():
                shutil.rmtree(target)
            shutil.copytree(item, target)
        else:
            shutil.copy2(item, target)


def _windows_cleanup_script(setup_path: Path, app_dir: Path) -> Path:
    """Ecrit un script batch qui installe puis supprime l'installeur temporaire."""
    script = setup_path.with_name(setup_path.name + ".cleanup.cmd")
    lines = [
        "@echo off",
        "chcp 65001 >nul",
        f'start "" /wait "{setup_path}" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART '
        f'/CLOSEAPPLICATIONS /FORCECLOSEAPPLICATIONS "/DIR={app_dir}"',
        "set /a tries=0",
        ":retry",
        f'if not exist "{setup_path}" goto done',
        f'del /f /q "{setup_path}" >nul 2>&1',
        f'if not exist "{setup_path}" goto done',
        "set /a tries+=1",
        "if %tries% GEQ 30 goto done",
        "ping -n 2 127.0.0.1 >nul",
        "goto retry",
        ":done",
        'del /f /q "%~f0" >nul 2>&1',
    ]
    script.write_text("\r\n".join(lines) + "\r\n", encoding="utf-8")
    return script


def _update_windows_installed(setup_path: Path, app_dir: Path) -> tuple[bool, str]:
    script = _windows_cleanup_script(setup_path, app_dir)
    flags = (getattr(subprocess, "DETACHED_PROCESS", 0)
             | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0))
    try:
        subprocess.Popen(["cmd", "/c", str(script)], close_fds=True,
                         creationflags=flags, cwd=str(setup_path.parent))
    except OSError as exc:
        script.unlink(missing_ok=True)
        setup_path.unlink(missing_ok=True)
        return False, f"lancement de l'installeur impossible : {exc}"
    threading.Thread(target=_delayed_exit, args=(0, 3.0), daemon=True).start()
    return True, "installeur lance en mode silencieux"


def _update_windows_portable(zip_path: Path, app_dir: Path) -> tuple[bool, str]:
    tmp = Path(tempfile.mkdtemp(prefix="dogruluk-portable-"))
    try:
        with zipfile.ZipFile(zip_path) as zf:
            zf.extractall(tmp)
        if (tmp / "app" / "main.py").exists():
            src = tmp
        else:
            candidates = [p for p in tmp.iterdir() if (p / "app" / "main.py").exists()]
            if not candidates:
                return False, "archive portable invalide (app/main.py absent)"
            src = candidates[0]
        _copy_tree_over(src, app_dir)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    bat = app_dir / "run_windows.bat"
    if not bat.exists():
        bat = app_dir / "run_portable.bat"
    if bat.exists():
        env = dict(os.environ)
        env["VDF_SILENT"] = "1"
        flags = (getattr(subprocess, "DETACHED_PROCESS", 0)
                 | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0))
        subprocess.Popen(
            ["cmd", "/c", "ping -n 3 127.0.0.1 >nul & call " + bat.name],
            cwd=str(app_dir), env=env, creationflags=flags)
        threading.Thread(target=_delayed_exit, args=(0, 2.0), daemon=True).start()
        return True, "fichiers portables remplaces, redemarrage"
    return True, "fichiers portables remplaces (redemarrage manuel necessaire)"


def _systemd_active() -> bool:
    return shutil.which("systemctl") is not None and Path("/run/systemd/system").is_dir()


def _run_outside_service(cmd: list[str], env: dict[str, str] | None = None,
                         timeout: int = 900) -> subprocess.CompletedProcess:
    """Execute une commande dans une unite systemd separee.

    Le service dogruluk est redemarre par le script post-installation : sans
    unite separee, systemd tuerait le gestionnaire de paquets en plein travail.
    """
    full_env = dict(os.environ)
    if env:
        full_env.update(env)
    if shutil.which("systemd-run") and _systemd_active():
        unit = f"dogruluk-update-{int(time.time())}"
        args = ["systemd-run", "--quiet", "--collect", "--wait", "--pipe",
                "--unit", unit]
        for key, val in (env or {}).items():
            args.append(f"--setenv={key}={val}")
        args += ["--"] + cmd
        try:
            return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(cmd, 124, "delai depasse")
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, env=full_env, timeout=timeout)


def _schedule_restart() -> bool:
    """Programme le redemarrage du service hors du service courant."""
    if shutil.which("systemd-run") and _systemd_active():
        r = _run_quiet(["systemd-run", "--quiet", "--collect", "--on-active=2",
                        "systemctl", "restart", "dogruluk.service"])
        if r is not None and r.returncode == 0:
            return True
    return False


def _restart_or_exit() -> None:
    if not _schedule_restart():
        # Restart=on-failure relancera le service avec le nouveau code.
        threading.Thread(target=_delayed_exit, args=(1, 1.0), daemon=True).start()


def _update_linux_pkg(kind: str, pkg_path: Path) -> tuple[bool, str]:
    if os.geteuid() != 0:
        return False, "droits root requis pour installer le paquet"
    env = {"DEBIAN_FRONTEND": "noninteractive"}
    if kind == "deb":
        if shutil.which("apt-get"):
            cmd = ["apt-get", "install", "-y", str(pkg_path)]
        elif shutil.which("dpkg"):
            cmd = ["dpkg", "-i", str(pkg_path)]
        else:
            return False, "apt-get/dpkg introuvable"
    else:
        if shutil.which("dnf"):
            cmd = ["dnf", "install", "-y", str(pkg_path)]
        elif shutil.which("yum"):
            cmd = ["yum", "install", "-y", str(pkg_path)]
        elif shutil.which("zypper"):
            cmd = ["zypper", "--non-interactive", "install", str(pkg_path)]
        elif shutil.which("rpm"):
            cmd = ["rpm", "-Uvh", str(pkg_path)]
        else:
            return False, "dnf/yum/zypper/rpm introuvable"
    try:
        r = _run_outside_service(cmd, env=env)
    except Exception as exc:
        return False, f"installation impossible : {exc}"
    if r.returncode != 0:
        return False, f"echec installation : {(r.stdout or '')[-300:].strip()}"
    return True, "paquet installe, service redemarre"


def _update_appimage_direct(asset_url: str, filename: str,
                            expected_sha256: str | None = None) -> tuple[bool, str]:
    target = Path(os.environ.get("APPIMAGE") or "")
    if not target.is_file():
        return False, "chemin de l'AppImage introuvable"
    tmp = _download_to_temp(asset_url, filename, expected_sha256=expected_sha256)
    try:
        os.chmod(tmp, 0o755)
        new_file = target.with_name(target.name + ".new")
        shutil.copyfile(tmp, new_file)
        os.chmod(new_file, 0o755)
        os.replace(new_file, target)
    except OSError as exc:
        return False, f"remplacement de l'AppImage impossible : {exc}"
    finally:
        tmp.unlink(missing_ok=True)
    try:
        subprocess.Popen([str(target)], stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        return True, "AppImage remplacee (relancez l'application)"
    threading.Thread(target=_delayed_exit, args=(0, 2.0), daemon=True).start()
    return True, "AppImage remplacee, redemarrage"


def _update_appimage_extracted(asset_url: str, filename: str,
                               expected_sha256: str | None = None) -> tuple[bool, str]:
    if os.geteuid() != 0:
        return False, "droits root requis pour remplacer l'AppImage"
    install_dir = Path(os.environ.get("VDF_INSTALL_DIR") or "/opt/dogruluk")
    cur_dir = install_dir / "squashfs-root"
    cur_img = install_dir / "dogruluk.AppImage"
    if not cur_dir.is_dir():
        return False, f"dossier AppImage introuvable : {cur_dir}"
    tmp = _download_to_temp(asset_url, filename, expected_sha256=expected_sha256)
    try:
        os.chmod(tmp, 0o755)
        new_img = install_dir / "dogruluk.AppImage.new"
        shutil.copyfile(tmp, new_img)
        os.chmod(new_img, 0o755)
    except OSError as exc:
        tmp.unlink(missing_ok=True)
        return False, f"copie de la nouvelle AppImage impossible : {exc}"
    finally:
        tmp.unlink(missing_ok=True)

    old_dir = install_dir / "squashfs-root.old"
    backup_img = install_dir / "dogruluk.AppImage.old"
    shutil.rmtree(old_dir, ignore_errors=True)
    try:
        os.replace(cur_dir, old_dir)
        if cur_img.exists():
            os.replace(cur_img, backup_img)
        os.replace(new_img, cur_img)
        r = subprocess.run([str(cur_img), "--appimage-extract"], cwd=str(install_dir),
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=300)
        if r.returncode != 0 or not cur_dir.is_dir():
            shutil.rmtree(cur_dir, ignore_errors=True)
            if old_dir.exists():
                os.replace(old_dir, cur_dir)
            if backup_img.exists():
                os.replace(backup_img, cur_img)
            return False, "extraction de la nouvelle AppImage impossible"
    except Exception as exc:
        shutil.rmtree(cur_dir, ignore_errors=True)
        if old_dir.exists():
            os.replace(old_dir, cur_dir)
        if backup_img.exists():
            os.replace(backup_img, cur_img)
        return False, f"mise a jour AppImage impossible : {exc}"
    shutil.rmtree(old_dir, ignore_errors=True)
    backup_img.unlink(missing_ok=True)
    _restart_or_exit()
    return True, "AppImage remplacee, redemarrage du service"


def _update_linux_source(asset_url: str, filename: str,
                         expected_sha256: str | None = None) -> tuple[bool, str]:
    if os.geteuid() != 0:
        return False, "droits root requis pour mettre a jour le code source"
    install_dir = APP_ROOT
    tmp = _download_to_temp(asset_url, filename, expected_sha256=expected_sha256)
    work = Path(tempfile.mkdtemp(prefix="dogruluk-src-"))
    try:
        with tarfile.open(tmp) as tf:
            tf.extractall(work)
        if (work / "app" / "main.py").exists():
            src = work
        else:
            candidates = [p for p in work.iterdir() if (p / "app" / "main.py").exists()]
            if not candidates:
                return False, "archive source invalide (app/main.py absent)"
            src = candidates[0]
        _copy_tree_over(src, install_dir)
    except Exception as exc:
        return False, f"extraction du code source impossible : {exc}"
    finally:
        tmp.unlink(missing_ok=True)
        shutil.rmtree(work, ignore_errors=True)

    venv_py = install_dir / ".venv" / "bin" / "python"
    requirements = install_dir / "requirements.txt"
    if venv_py.exists() and requirements.exists():
        try:
            subprocess.run(
                [str(venv_py), "-m", "pip", "install", "--no-cache-dir", "-q",
                 "--disable-pip-version-check", "-r", str(requirements)],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=300)
        except Exception:
            pass  # les dependances seront verifiees au prochain demarrage
    _restart_or_exit()
    return True, "code source remplace, redemarrage du service"


def perform_update(mode: str, asset_url: str, filename: str,
                   repo: str = UPDATE_REPO,
                   expected_sha256: str | None = None) -> tuple[bool, str]:
    """Telecharge, verifie le SHA-256 et applique une mise a jour."""
    if mode == "windows-installed":
        tmp = _download_to_temp(asset_url, filename, repo, expected_sha256)
        ok = False
        try:
            ok, message = _update_windows_installed(tmp, APP_ROOT)
            return ok, message
        finally:
            if not ok:
                tmp.unlink(missing_ok=True)
            # sinon le script batch supprime l'installeur apres l'installation
    if mode == "windows-portable":
        tmp = _download_to_temp(asset_url, filename, repo, expected_sha256)
        try:
            return _update_windows_portable(tmp, APP_ROOT)
        finally:
            tmp.unlink(missing_ok=True)
    if mode in ("deb", "rpm"):
        tmp = _download_to_temp(asset_url, filename, repo, expected_sha256)
        try:
            return _update_linux_pkg(mode, tmp)
        finally:
            tmp.unlink(missing_ok=True)
    if mode == "appimage":
        return _update_appimage_direct(asset_url, filename, expected_sha256=expected_sha256)
    if mode == "appimage-system":
        return _update_appimage_extracted(asset_url, filename, expected_sha256=expected_sha256)
    if mode == "linux-source":
        return _update_linux_source(asset_url, filename, expected_sha256=expected_sha256)
    return False, f"mode non gere : {mode}"


# ---------------------------------------------------------------------------
# Verification periodique
# ---------------------------------------------------------------------------
def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def status() -> dict:
    """Etat de la mise a jour automatique, expose par /api/info."""
    mode = str(_state.get("mode") or detect_mode())
    _state["mode"] = mode
    if mode == "docker":
        managed = "watchtower (Docker) / minuterie systemd dogruluk-update.timer (Podman)"
    elif mode == "source-local":
        managed = "manuel (copie de developpement)"
    elif AUTO_UPDATE:
        managed = "application"
    else:
        managed = "desactive"
    return {
        "enabled": bool(AUTO_UPDATE),
        "mode": mode,
        "managed_by": managed,
        "current_version": VERSION,
        "latest_version": _state.get("latest_version") or "",
        "last_check": _state.get("last_check") or "",
        "last_result": _state.get("last_result") or "",
        "last_error": _state.get("last_error") or "",
        "interval_seconds": UPDATE_INTERVAL,
    }


def check_and_update(mode: str | None = None, repo: str = UPDATE_REPO) -> dict:
    """Verifie la derniere release et applique la mise a jour si besoin."""
    mode = mode or detect_mode()
    _state["mode"] = mode
    _state["last_check"] = _now()
    if not AUTO_UPDATE:
        return {"updated": False, "reason": "desactive"}
    if mode in _MODES_SANS_MAJ_APPLICATIVE:
        return {"updated": False, "reason": f"mode {mode}"}
    try:
        release = fetch_latest(repo)
    except Exception as exc:
        _state["last_error"] = f"verification impossible : {exc}"
        _state["last_result"] = "verification impossible"
        log.warning("Mise a jour : verification impossible : %s", exc)
        return {"updated": False, "error": str(exc)}
    latest = release["version"]
    _state["latest_version"] = latest
    if not is_newer(latest, VERSION):
        _state["last_error"] = ""
        _state["last_result"] = "a jour"
        return {"updated": False, "latest": latest}
    asset = asset_for(mode, latest, platform.machine())
    if not asset or asset not in release["assets"]:
        msg = f"fichier {asset!r} absent de la release {release['tag']}"
        _state["last_error"] = msg
        _state["last_result"] = "fichier introuvable"
        log.warning("Mise a jour : %s", msg)
        return {"updated": False, "error": msg}
    digest = expected_sha256(release, asset, repo)
    if not digest:
        msg = f"empreinte SHA-256 introuvable pour {asset} : mise a jour refusee"
        _state["last_error"] = msg
        _state["last_result"] = "empreinte introuvable"
        log.warning("Mise a jour : %s", msg)
        return {"updated": False, "error": msg}
    log.info("Mise a jour %s -> %s (%s)", VERSION, latest, asset)
    try:
        ok, message = perform_update(mode, release["assets"][asset], asset, repo,
                                     expected_sha256=digest)
    except Exception as exc:
        ok, message = False, str(exc)
    if ok:
        _state["last_error"] = ""
        _state["last_result"] = f"mise a jour vers {latest} : {message}"
        log.info("Mise a jour : %s", message)
    else:
        _state["last_error"] = message
        _state["last_result"] = "echec de la mise a jour"
        log.warning("Mise a jour : echec : %s", message)
    return {"updated": ok, "latest": latest, "message": message}


def _loop() -> None:
    delay = max(5, UPDATE_STARTUP_DELAY)
    time.sleep(delay)
    while True:
        try:
            res = check_and_update()
            if res.get("updated"):
                return
        except Exception:
            log.exception("Mise a jour : erreur inattendue")
        interval = max(60, UPDATE_INTERVAL)
        time.sleep(interval)


def start_background() -> None:
    """Demarre la verification periodique en arriere-plan."""
    global _started
    mode = detect_mode()
    _state["mode"] = mode
    if not AUTO_UPDATE or mode in _MODES_SANS_MAJ_APPLICATIVE:
        return
    with _lock:
        if _started:
            return
        _started = True
    threading.Thread(target=_loop, name="dogruluk-updater", daemon=True).start()
