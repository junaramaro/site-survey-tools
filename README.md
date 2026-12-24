# Site Survey Tools for SketchUp

Property lines, lot subdivision, ground models and earthwork volumes, with real
northings, eastings and elevations.

## What it does

- **Property Line** draws a boundary from bearings and distances, a CSV or DXF
  file, or edges in the model. It handles curves, checks closure and labels every
  course.
- **Subdivide** divides a parcel into equal lots, lots of a set area, or unequal
  lots by area, percent, ratio or frontage. Lots can be edited afterwards, and
  division lines dragged.
- **Toposolid** makes solid ground.
  - **Draw** it with lines, arcs, circles, curves or picked edges and faces.
  - **Import** it from CSV, DXF or contour lines.
  - **Shape** it with points, split lines, contour lines, slopes and a new outline,
    or bring it up or down to a slab.
  - **Cut** it with footings, basements or any closed solid. It works out what is
    dug, what stays, overcut, backfill and soil to remove.
- **Coordinates** ties one point of the model to its real position, reads the
  coordinates of any point, and places labels with styles you can change.

Click the version number at the top right of the window, or open
**Extensions > Site Survey Tools > About Site Survey Tools**, to see which version
you have.

## Install

1. Download `dist/site_survey_tools_2.2.0.rbz`.
2. In SketchUp, open **Extension Manager > Install Extension** and choose the file.
3. Restart SketchUp and open **Extensions > Site Survey Tools**.

The extension is not signed. If it does not load, change the loading policy with
the gear icon in Extension Manager. Install it separately in each SketchUp version.

Needs SketchUp 2017 or newer.

## Good to know

- Save your model first, or try it on a copy.
- Check one result by hand before using areas or volumes for quantities, and have
  boundaries confirmed by a licensed surveyor.
- Property lines and subdivision have been used in SketchUp 2020. The code is
  tested outside SketchUp on Ruby 2.5, 3.2 and 3.4, the versions in SketchUp 2020
  to 2027. The drawing, shaping and cutting tools have not yet been confirmed
  inside SketchUp.
- If [Solid Doctor](https://github.com/junaramaro/solid-doctor) is installed, it
  explains why a solid cannot be used for cutting.

The `examples` folder has sample property lines as CSV files.

## For developers

To build the installer, zip `site_survey_tools.rb` and the `site_survey_tools`
folder together and rename the file to `.rbz`.
