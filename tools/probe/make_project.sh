#!/bin/sh
# Create the disposable project and second worktree used by DB-02.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
P="$ROOT/.probe/project"
[ ! -e "$P" ] || { echo "Already exists: $P"; exit 1; }
mkdir -p "$P"
cd "$P"
git init -q -b main
printf 'def add(a, b):\n    return a + b\n' > calc.py
printf 'import unittest\nfrom calc import add\n\n\nclass T(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 2), 4)\n\n\nif __name__ == "__main__":\n    unittest.main()\n' > test_calc.py
git add .
git -c user.name=Probe -c user.email=probe@example.invalid -c commit.gpgsign=false commit -qm "Probe fixture"
git worktree add -q -b second ../project-second
echo "Created $P and $ROOT/.probe/project-second"
