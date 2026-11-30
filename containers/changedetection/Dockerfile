# changedetection.io + the CloakBrowser stealth fetcher plugin.
# The plugin launches Chromium inside this container (it cannot use the sockpuppetbrowser
# sidecar), so the image needs Chromium's system libraries. The CloakBrowser binary itself is
# closed source and is downloaded at runtime into CLOAKBROWSER_CACHE_DIR, not baked in here.
FROM ghcr.io/dgtlmoon/changedetection.io:0.71.1@sha256:abac7e59b7dd891e25b4f9aba264335fc382c4bfd0fea57c33b0aca336784351

# renovate: datasource=pypi depName=changedetection.io-cloak-browser
ARG CLOAK_PLUGIN_VERSION=0.1.1
# renovate: datasource=pypi depName=cloakbrowser
ARG CLOAKBROWSER_VERSION=0.7.3

# Chromium runtime libraries, matched to the image's own Playwright version
RUN playwright install-deps chromium \
    && rm -rf /var/lib/apt/lists/*

# --no-deps on the plugin: it requires the changedetection.io PyPI package, which the image
# runs from source in /app instead, so a normal install would pull a second copy.
# cloakbrowser's own deps (playwright, httpx, cryptography) already ship in the base image.
RUN pip install --no-cache-dir --no-deps "changedetection.io-cloak-browser==${CLOAK_PLUGIN_VERSION}" \
    && pip install --no-cache-dir "cloakbrowser==${CLOAKBROWSER_VERSION}" \
    && python3 -c "import changedetection_cloak_browser, cloakbrowser"

# cloakbrowser >=0.7 opens contexts with no_viewport=True unless a viewport is passed, so
# page.viewport_size is None and changedetection's screenshot step crashes ("'NoneType' object is
# not subscriptable") on every fetch. Plugin 0.1.1 passes none; give it changedetection's default.
RUN f="$(python3 -c 'import changedetection_cloak_browser.fetcher as m; print(m.__file__)')" \
    && sed -i "s|accept_downloads=False,|accept_downloads=False, viewport={'width': 1280, 'height': 1024},|" "${f}" \
    && grep -q "viewport={'width': 1280" "${f}" \
    && python3 -c "import changedetection_cloak_browser.fetcher"
