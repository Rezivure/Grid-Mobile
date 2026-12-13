#!/usr/bin/env bash
# Native crypto regression tests using the exact plugin in pubspec.lock.
set -euo pipefail
cd "$(dirname "$0")/../.."
flutter pub get
python3 - <<'PYTHON'
import json
from pathlib import Path
import shutil
from urllib.parse import urljoin, urlparse, unquote
config = Path('.dart_tool/package_config.json').resolve()
package = next(p for p in json.loads(config.read_text())['packages'] if p['name'] == 'flutter_vodozemac')
source = Path(unquote(urlparse(urljoin(config.as_uri(), package['rootUri'])).path)) / 'rust'
shutil.copytree(source, Path('build/agent-crypto/rust'), dirs_exist_ok=True)
PYTHON
cargo build --locked --manifest-path build/agent-crypto/rust/Cargo.toml --target-dir build/agent-crypto/target
GRID_TEST_CRYPTO_LIBRARY="$PWD/build/agent-crypto/target/debug/" flutter test test-infra/crypto/agent_encryption_test.dart --reporter expanded
