#!/usr/bin/env python3
"""Compile the actual Supabase response validation and error messages in isolation."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Core/Supabase/SupabaseService.swift").read_text()
fixture = (root / "Tests/SupabaseErrorRegressionTests.swift").read_text()


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, f"Missing or duplicate declaration: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError(f"Unbalanced declaration: {marker}")


extractions = {
    "// EXTRACTED_VALIDATION": "\n\n".join(block(production, marker) for marker in [
        "private func validate(_ response:",
        "private static func extractRawAuthErrorMessage(from",
        "private static func userFacingAuthErrorMessage(_ raw:",
        "private func shouldInvalidateSessionOnRefreshError(_ error:",
    ]),
    "// EXTRACTED_ERRORS": block(production, "enum SupabaseError: LocalizedError"),
}
for marker, extracted in extractions.items():
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, extracted)

with tempfile.TemporaryDirectory(prefix="tum-supabase-errors-") as directory:
    temporary = Path(directory)
    source = temporary / "SupabaseErrorTests.swift"
    executable = temporary / "supabase-error-tests"
    source.write_text(fixture)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(temporary / "module-cache"), str(source), "-o", str(executable)],
        check=True, timeout=60,
    )
    subprocess.run([str(executable)], check=True, timeout=30)
