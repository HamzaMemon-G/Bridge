# Splice

[Splice.svg](Splice.svg) is the editable master. Its square canvas contains the Signal Orange background and two separate paths in the Splice group. Edit those paths in place. Keep the layer IDs, view box and group transform intact. The rounded macOS treatment belongs to the generator.

| Use | Color |
|---|---|
| App tile and social avatar | Carbon #161917 on Signal Orange #FF6845 |
| Dark toolbar | Signal Orange #FF6845 |
| Light documents | Carbon #161917 |
| Inverted documents | White #FFFFFF |
| Menu bar | System-tinted monochrome template |
| Mixer labels | Warm White #F5F3EB |

Keep the symbol proportions intact. Use the full square master when the platform applies its own mask. Avoid gradients, shadows and separate colors for the two halves.

Run `python3 Assets/generate.py` for transparent Carbon, Signal and White SVGs and the macOS icon source under `target/branding/`. Run `bash Assets/icon.sh` for the multi-resolution ICNS. Both app and driver builds perform this step. The application loads small pre-rendered masks once. It does not parse SVG on the audio thread.
