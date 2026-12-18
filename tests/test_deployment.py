from pathlib import Path


def test_ci_and_release_workflows_publish_expected_tags():
    ci = Path(".github/workflows/ci.yml").read_text(encoding="utf-8")
    release = Path(".github/workflows/release.yml").read_text(encoding="utf-8")

    assert "python -m invoke black-check" in ci
    assert "python -m invoke flake8-check" in ci
    assert "python -m invoke test-python" in ci
    assert "python -m invoke check-js" in ci
    assert "python -m invoke install-browser" in ci
    assert "E2E_BROWSER_CHANNEL" not in ci
    assert "python -m invoke browser-e2e" in ci
    assert "passkey-browser-e2e" in ci
    assert "linux/amd64" in ci and "linux/arm64" in ci
    assert "sha-${{ github.sha }}" in ci
    assert "workflow_run:" in release
    assert '--tag "$IMAGE:$RELEASE_VERSION"' in release
    assert '--tag "$IMAGE:latest"' in release
    assert "WEBHOOKER_PRODUCTION_WAKE_URL" in release


def test_webhooker_bundle_matches_published_image_contract():
    production = Path("deploy/webhooker/config/tracy-production.yaml").read_text(encoding="utf-8")
    review = Path("deploy/webhooker/config/tracy-review.yaml").read_text(encoding="utf-8")
    production_compose = Path("deploy/webhooker/compose.production.yml").read_text(encoding="utf-8")
    review_compose = Path("deploy/webhooker/compose.review.yml").read_text(encoding="utf-8")
    review_workflow = Path(".github/workflows/pr-review.yml").read_text(encoding="utf-8")

    assert "repository: malaber/tracy" in production
    assert "production_tag_template: sha-{sha}" in production
    assert "tag_template: pr-{pr}-{sha7}" in review
    assert "image: ${APP_IMAGE}" in production_compose
    for compose in (production_compose, review_compose):
        assert "APP_BASE_URL: https://${APP_HOSTNAME}" in compose
        assert "WEBAUTHN_RP_ID: ${APP_HOSTNAME}" in compose
        assert "SECRET_KEY: ${TRACY_SECRET_KEY}" in compose
        assert 'SECURE_COOKIES: "true"' in compose
    assert "WEBHOOKER_REVIEW_WAKE_URL" in review_workflow
    assert "pr-${{ github.event.pull_request.number }}.pr.tracy.malaber.de" in review_workflow


def test_release_attaches_validated_screenshots_to_its_own_tag():
    release = Path(".github/workflows/release.yml").read_text()
    screenshots = Path(".github/workflows/app-store-screenshots.yml").read_text()
    assert "needs: [version, release]" in release
    assert "ref: ${{ needs.version.outputs.git_tag }}" in release
    assert "needs: [version, screenshots]" in release
    assert "name: tracy-app-store-screenshots" in release
    assert "RELEASE_TAG: ${{ needs.version.outputs.git_tag }}" in release
    assert 'gh release upload "$RELEASE_TAG" screenshots/*.zip --clobber' in release
    assert "## iOS screenshots" in release
    assert "if-no-files-found: error" in screenshots
