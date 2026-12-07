FROM swift:6.3
# The tools AssetKit shells out to: rsvg-convert (SVG), pdftocairo (PDF), heif-convert (HEIC)
RUN apt-get update \
    && apt-get install -y --no-install-recommends librsvg2-bin poppler-utils libheif-examples \
    && rm -rf /var/lib/apt/lists/*
