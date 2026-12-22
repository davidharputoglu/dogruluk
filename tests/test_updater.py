"""Tests unitaires de la mise a jour automatique (sans reseau)."""
from __future__ import annotations

import hashlib
import io
import os
import sys
import tempfile
from pathlib import Path

_tmp = tempfile.mkdtemp(prefix="vdf_update_test_")
os.environ["VDF_DATA_DIR"] = _tmp
os.environ["VDF_EXPORT_DIR"] = _tmp
os.environ.setdefault("VDF_UPDATE_STARTUP_DELAY", "9999")

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from app import updater  # noqa: E402


def test_version_comparison():
    assert updater.version_key("v0.1.1") == (0, 1, 1)
    assert updater.version_key("0.1") == (0, 1, 0)
    assert updater.is_newer("0.1.2", "0.1.1")
    assert updater.is_newer("0.2.0", "0.1.9")
    assert not updater.is_newer("0.1.1", "0.1.1")
    assert not updater.is_newer("0.1.0", "0.1.1")
    assert not updater.is_newer("", "0.1.1")


def test_asset_names_per_mode_and_arch():
    assert updater.asset_for("windows-installed", "0.1.2") == "dogruluk-0.1.2-setup.exe"
    assert updater.asset_for("windows-portable", "0.1.2") == "dogruluk-0.1.2-windows-portable.zip"
    assert updater.asset_for("linux-source", "0.1.2") == "dogruluk-0.1.2-source.tar.gz"
    assert updater.asset_for("deb", "0.1.2", "x86_64") == "dogruluk_0.1.2_amd64.deb"
    assert updater.asset_for("rpm", "0.1.2", "aarch64") == "dogruluk-0.1.2-aarch64.rpm"
    assert updater.asset_for("appimage", "0.1.2", "armv7l") == "dogruluk-0.1.2-armhf.AppImage"
    assert updater.asset_for("appimage-system", "0.1.2", "x86_64") == "dogruluk-0.1.2-x86_64.AppImage"
    assert updater.asset_for("deb", "0.1.2", "mips") is None
    assert updater.asset_for("docker", "0.1.2", "x86_64") is None


def test_download_url_must_be_official_release():
    ok = "https://github.com/davidharputoglu/dogruluk/releases/download/v0.1.2/dogruluk-0.1.2-setup.exe"
    assert updater.safe_download_url(ok)
    assert not updater.safe_download_url("https://evil.example/dogruluk-0.1.2-setup.exe")
    assert not updater.safe_download_url(
        "https://github.com/other/repo/releases/download/v0.1.2/dogruluk-0.1.2-setup.exe")
    assert not updater.safe_download_url("http://github.com/davidharputoglu/dogruluk/releases/download/x/y")
    assert not updater.safe_download_url(ok.replace("releases/download/", "releases/download/../"))


def test_copy_tree_over_keeps_local_data():
    src = Path(tempfile.mkdtemp(prefix="vdf_src_"))
    dst = Path(tempfile.mkdtemp(prefix="vdf_dst_"))
    (src / "app").mkdir()
    (src / "app" / "main.py").write_text("nouveau", encoding="utf-8")
    (src / "data").mkdir()
    (src / "data" / "verif.db").write_text("ne pas ecraser", encoding="utf-8")
    (dst / "data").mkdir()
    (dst / "data" / "verif.db").write_text("anciennes donnees", encoding="utf-8")
    (dst / "app").mkdir()
    (dst / "app" / "main.py").write_text("ancien", encoding="utf-8")

    updater._copy_tree_over(src, dst)

    assert (dst / "app" / "main.py").read_text(encoding="utf-8") == "nouveau"
    assert (dst / "data" / "verif.db").read_text(encoding="utf-8") == "anciennes donnees"


def test_detect_mode_docker_and_status():
    old = os.environ.get("VDF_INSTALL_MODE")
    os.environ["VDF_INSTALL_MODE"] = "docker"
    try:
        assert updater.detect_mode() == "docker"
        updater._state["mode"] = "docker"
        st = updater.status()
        assert st["mode"] == "docker"
        assert "watchtower" in st["managed_by"]
        assert st["current_version"] == updater.VERSION
    finally:
        if old is None:
            os.environ.pop("VDF_INSTALL_MODE", None)
        else:
            os.environ["VDF_INSTALL_MODE"] = old


def test_check_and_update_skips_managed_modes(monkeypatch):
    monkeypatch.setattr(updater, "AUTO_UPDATE", True)
    res = updater.check_and_update(mode="docker")
    assert res["updated"] is False
    res2 = updater.check_and_update(mode="source-local")
    assert res2["updated"] is False


def test_parse_checksums_and_sha256():
    payload = b"contenu de test"
    path = Path(tempfile.mkdtemp(prefix="vdf_sha_")) / "fichier.bin"
    path.write_bytes(payload)
    expected = hashlib.sha256(payload).hexdigest()
    assert updater.sha256_file(path) == expected
    parsed = updater.parse_checksums(
        f"{expected}  dogruluk-0.1.2-setup.exe\n"
        f"{'0' * 64} *dogruluk_0.1.2_amd64.deb\n"
        "ligne invalide\n"
    )
    assert parsed["dogruluk-0.1.2-setup.exe"] == expected
    assert parsed["dogruluk_0.1.2_amd64.deb"] == "0" * 64
    assert updater.normalize_sha256("sha256:" + expected) == expected
    assert updater.normalize_sha256(expected.upper()) == expected
    assert updater.normalize_sha256("abc") is None
    assert updater.normalize_sha256("") is None


def test_expected_sha256_prefers_checksum_file_then_api_digest():
    digest_a = "a" * 64
    digest_b = "b" * 64
    release = {
        "assets": {"fichier.bin": "https://exemple/fichier.bin"},
        "digests": {"fichier.bin": digest_b},
        "checksums": {"fichier.bin": digest_a},
    }
    assert updater.expected_sha256(release, "fichier.bin") == digest_a
    release["checksums"] = {}
    assert updater.expected_sha256(release, "fichier.bin") == digest_b
    assert updater.expected_sha256(release, "absent.bin") is None


def test_download_verifies_sha256_and_removes_temp(monkeypatch):
    payload = b"contenu telecharge"
    good = hashlib.sha256(payload).hexdigest()
    tmpdir = Path(tempfile.mkdtemp(prefix="vdf_dl_"))

    def fake_mkstemp(prefix="", suffix=""):
        path = tmpdir / (prefix + "x" + suffix)
        fd = os.open(path, os.O_CREAT | os.O_RDWR)
        return fd, str(path)

    class FakeResp(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

    monkeypatch.setattr(updater, "safe_download_url", lambda url, repo=None: True)
    monkeypatch.setattr(updater.tempfile, "mkstemp", fake_mkstemp)
    monkeypatch.setattr(updater.urllib.request, "urlopen",
                        lambda req, timeout=None: FakeResp(payload))

    got = updater._download_to_temp("https://github.com/x/y", "f.bin", expected_sha256=good)
    assert got.read_bytes() == payload
    got.unlink()

    for bad in ("0" * 64, None, "pas-une-empreinte"):
        try:
            updater._download_to_temp("https://github.com/x/y", "f.bin", expected_sha256=bad)
        except RuntimeError:
            pass
        else:
            raise AssertionError("telechargement accepte avec une empreinte invalide")
        assert list(tmpdir.iterdir()) == []


def test_windows_setup_cleans_temp_installer(monkeypatch):
    tmpdir = Path(tempfile.mkdtemp(prefix="vdf_win_"))
    setup = tmpdir / "dogruluk-0.1.2-setup.exe"
    setup.write_bytes(b"exe")
    calls = []

    class FakePopen:
        def __init__(self, args, **kw):
            calls.append((args, kw))

    class NoThread:
        def __init__(self, *args, **kw):
            pass

        def start(self):
            pass

    monkeypatch.setattr(updater.subprocess, "Popen", FakePopen)
    monkeypatch.setattr(updater.threading, "Thread", NoThread)
    ok, _ = updater._update_windows_installed(setup, Path("C:/Dogruluk"))
    assert ok
    script = Path(calls[0][0][2])
    assert script.exists()
    text = script.read_text(encoding="utf-8")
    assert "/VERYSILENT" in text
    assert f'"{setup}"' in text
    assert f'del /f /q "{setup}"' in text
    assert "%~f0" in text
    script.unlink()
    setup.unlink()
