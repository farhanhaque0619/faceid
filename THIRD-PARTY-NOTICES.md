# Third-party notices

## Glance by Jonathan Zhou

https://github.com/jonnyoo/glance, MIT License, Copyright (c) 2026 Jonathan Zhou

This project follows the idea, the overall design and several techniques of that
app. The files that reuse or closely follow its code say so at the top. The
converted Core ML model package is also taken from that repository. The license
text is the one in [LICENSE](LICENSE), which carries its copyright line.

## SkyLightWindow by Lakr233

https://github.com/Lakr233/SkyLightWindow, MIT License, Copyright (c) Lakr233

`Glance/Notch/LockScreenSpace.swift` adapts its way of showing a window above
the lock screen.

## mediaremote-adapter by ungive

https://github.com/ungive/mediaremote-adapter, BSD 3-Clause License

The idea of reaching MediaRemote through the Perl that comes with macOS is from there.
`MediaHelper/MediaHelper.m` was written from scratch and contains none of its code.

## Turning headphones

The frames in `Glance/Resources/Headphones` were cut from short videos that the project's
owner made with ChatGPT for Glance. They show no logos.

## InsightFace face recognition model

https://github.com/deepinsight/insightface

`ArcFace.mlpackage` is the `w600k_mbf` model (MobileFaceNet, trained on
WebFace600K) from InsightFace's `buffalo_s` package.

**The code of InsightFace is MIT licensed, but its pretrained models are offered
for non-commercial research purposes only.** The MIT license of this project
doesn't change that. To sell an app built from this source, or to use it
commercially in another way, replace the model or get a license from
InsightFace. See "Replacing the model" in the README.
