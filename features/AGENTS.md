# Features

## Screenshots

Use `make screenshot` to check UI changes visually. It builds and launches the app, saves a PNG of the window, prints its path, and quits.

```bash
make screenshot                             # Normal launch, saved to tmp/titan.png
make screenshot SCREEN=dashboard            # Open one screen directly, saved to tmp/titan-dashboard.png
make screenshot SCREEN=dashboard OUTPUT=/tmp/a.png
```

`SCREEN` is the id of a `PreviewScreen` listed in `features/Sources/App/PreviewScreens.swift`. To add one, append an entry there that builds the view and its model. Preview screens always run on an empty in-memory database, never the real file; pass `seed` to fill it with test data. An unknown id fails and prints the available ones.

Preview screens and their test data are debug only: wrap them in `#if DEBUG`.

If the script cannot capture the window, see the permissions and exit codes at the top of `scripts/screenshot.sh`.
