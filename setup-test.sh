#!/bin/sh
# A fresh checkout has no out/ dir, but the test deploys the real Uniswap V3
# factory/pool from pre-compiled solc-0.7.6 artifacts via
# deployCode("UniswapV3Factory.sol:UniswapV3Factory"), which resolves from out/.
# Copy the shipped artifacts there, then build and test.
set -e
cd "$(dirname "$0")"
forge build
mkdir -p out
cp -R test-artifacts/UniswapV3Factory.sol out/
cp -R test-artifacts/UniswapV3Pool.sol out/
echo "artifacts staged. running tests:"
forge test
