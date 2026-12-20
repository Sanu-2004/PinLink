"""Stage a release build of the single installed PinLink app.

The release is unsigned. Use the certificate already associated with the
current installation for local deployment. No keystore is read here.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / "app"
dest = root / "artifacts" / "android-companion"
dest.mkdir(parents=True, exist_ok=True)
flutter = shutil.which("flutter")
if not flutter:
    raise SystemExit("Add Flutter to PATH first")

with tempfile.TemporaryDirectory(prefix="pinlink-", dir=dest, ignore_cleanup_errors=True) as temp:
    work = Path(temp)
    for folder in ("lib", "android/app/src", "android/gradle"):
        shutil.copytree(app / folder, work / folder,
                        ignore=shutil.ignore_patterns("GeneratedPluginRegistrant.java"))
    for name in ("pubspec.yaml", "pubspec.lock", "android/gradle.properties",
                 "android/settings.gradle.kts", "android/build.gradle.kts",
                 "android/app/build.gradle.kts", "android/gradlew", "android/gradlew.bat"):
        if (app / name).exists():
            shutil.copy2(app / name, work / name)
    # Exclude the debug-only instrumentation plugin from this release staging
    # tree. Keep the original app, tests and locked runtime packages intact.
    spec = work / "pubspec.yaml"
    spec.write_text(spec.read_text(encoding="utf8").replace(
        "  integration_test:\n    sdk: flutter\n", ""), encoding="utf8")
    subprocess.run([flutter, "pub", "get", "--offline"], cwd=work, check=True)
    subprocess.run([flutter, "build", "apk", "--release", "--no-pub"],
                   cwd=work, check=True)
    shutil.copy2(work / "build/app/outputs/flutter-apk/app-release.apk",
                 dest / "pinlink-unsigned.apk")
