"""Build the janitor's Lambda package: janitor code + pinned boto3 (decision P5-8).

Reproducible: same inputs give a byte-identical zip (fixed timestamps, sorted entries,
no .pyc files), so Terraform only sees a change when the code or a version changes.

Run from this folder before terraform plan:
  python3 build.py            -> build/janitor.zip and its SHA-256
"""
import hashlib
import pathlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
JANITOR = HERE.parent / "janitor"
OUT = HERE / "build" / "janitor.zip"
CODE = ["janitor.py", "tag_coverage.py"]  # tag_coverage is imported by janitor
FIXED_TIME = (1980, 1, 1, 0, 0, 0)        # the earliest time a zip file can hold


def main():
    with tempfile.TemporaryDirectory() as tmp:
        stage = pathlib.Path(tmp)
        # Pure-Python wheels only, for the Lambda's Python and architecture (python3.15, arm64).
        subprocess.run([sys.executable, "-m", "pip", "install", "--quiet", "--no-compile",
                        "--target", str(stage), "--only-binary=:all:",
                        "--platform", "manylinux2014_aarch64", "--python-version", "3.15",
                        "--implementation", "cp",
                        "-r", str(JANITOR / "requirements.txt")], check=True)
        for name in CODE:
            shutil.copy2(JANITOR / name, stage / name)
        for junk in list(stage.glob("**/__pycache__")) + list(stage.glob("bin")):
            shutil.rmtree(junk)
        OUT.parent.mkdir(exist_ok=True)
        files = sorted(p for p in stage.rglob("*") if p.is_file())
        with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
            for path in files:
                info = zipfile.ZipInfo(path.relative_to(stage).as_posix(), FIXED_TIME)
                info.external_attr = 0o644 << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(info, path.read_bytes())
    digest = hashlib.sha256(OUT.read_bytes()).hexdigest()
    print(f"{OUT.relative_to(HERE)}: {len(files)} files, {OUT.stat().st_size / 1e6:.1f} MB, sha256 {digest}")


if __name__ == "__main__":
    main()
