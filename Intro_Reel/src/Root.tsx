import React from "react";
import { Composition } from "remotion";
import { CortexIntro } from "./CortexIntro";
import TL from "./timeline.json";

export const Root: React.FC = () => (
  <Composition
    id="CortexIntro"
    component={CortexIntro}
    durationInFrames={TL.durationSec * TL.fps}
    fps={TL.fps}
    width={1080}
    height={1920}
  />
);
