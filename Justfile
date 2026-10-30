build:
    swift build

test:
    swift test

release:
    swift build -c release

# Re-apply the exact ledger number patches to the vendored OpenAPI spec
exact-numbers:
    python3 scripts/exact-numbers.py

# Update changelog
changelog:
    cz ch

# Bump version according to changelog
bump: changelog
    cz bump
