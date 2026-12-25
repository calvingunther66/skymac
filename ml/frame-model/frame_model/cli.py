"""The steps, in order: `sample` chooses screens, `bundle` packs them for the notebook, which does the training, `judge` asks
Claude for test labels, and `export` writes the model that skymac loads. `fixture` and `parity` are for the Swift tests."""

import argparse


def main():
    parser = argparse.ArgumentParser(prog="frame-model", description=__doc__)
    parser.add_argument("step", choices=("sample", "bundle", "judge", "export", "fixture", "parity"))
    step = parser.parse_args().step
    # Each step loads only what it needs. torch alone takes seconds.
    if step in ("fixture", "parity"):
        from . import fixture

        getattr(fixture, step)()
    else:
        from importlib import import_module

        import_module(f".{step}", __package__).run()
