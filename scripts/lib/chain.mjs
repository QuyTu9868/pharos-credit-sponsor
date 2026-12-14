// Shared addresses and ABIs for the CreditSponsor scripts.
import { ethers } from "ethers";
import fs from "fs";

for (const f of [".env", "starter-kit/.env"]) {
  if (!fs.existsSync(f)) continue;
  for (const l of fs.readFileSync(f, "utf8").split(/\r?\n/)) {
    const m = l.match(/^([A-Z0-9_]+)=(.+)$/);
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].trim();
  }
}

export const SPONSOR = process.env.CREDIT_SPONSOR || "0x3492C55C33994A2303295374eB4D0EBE09B64833";
export const REGISTRY = "0x6971878D08a820dCd2ac83a879752788aDE4F6C5";
export const REFERENCE_APP = "0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983"; // run(n > 0) succeeds, run(0) reverts
export const DECISIONS = ["OK", "PAUSED", "CALLER_NOT_SENDER", "BAD_SHAPE", "TARGET_NOT_ALLOWED", "GAS_OVER_CAP", "OVERDUE", "OVER_CREDIT_LIMIT", "NOT_ENROLLED"];
const CTX = "(uint256 chainId,address sender,uint64 nonce,uint64 gasLimit,uint256 maxFeePerGas,uint256 effectivePriorityFeePerGas,(address to,uint256 value,bytes data)[] calls,bytes payerData) ctx";

export const provider = new ethers.JsonRpcProvider(process.env.PHAROS_RPC_URL || "https://atlantic.dplabs-internal.com", 688689, { staticNetwork: true });
export const sponsor = new ethers.Contract(SPONSOR, [
  `function willPay(${CTX}) returns (bool)`,
  `function decide(${CTX}) view returns (uint8)`,
  "function accounts(address) view returns (uint96 debt,uint32 dueEpoch,uint32 onTimeRepays,uint96 onTimePaid)",
  "function creditLimit(address) view returns (uint256)",
  "function isOverdue(address) view returns (bool)",
  "function enrolled(address) view returns (bool)",
  "function epoch() view returns (uint32)",
  "function maxGasLimit() view returns (uint64)",
  "function enroll(address,bool)",
  "function setTarget(address,bool)",
  "function advanceEpoch()",
  "function creditBack(address,uint256)",
  "function repay(address) payable",
  "event Charged(address indexed user,address indexed target,uint256 cost,uint256 debt,uint32 dueEpoch)",
  "event Repaid(address indexed user,address indexed payer,uint256 amount,uint256 debt,bool onTime)",
  "event CreditedBack(address indexed user,uint256 amount,uint256 debt)",
], provider);
export const registry = new ethers.Contract(REGISTRY, [
  "function lockedBalanceOf(address) view returns (uint256)",
  "function maxGasPriceOf(address) view returns (uint256)",
], provider);
export const app = new ethers.Interface(["function run(uint256)", "function play()"]);

/** Sum of one sponsor event's `key` argument in a receipt. */
export const eventSum = (receipt, name, key) =>
  receipt.logs
    .filter((l) => l.address.toLowerCase() === SPONSOR.toLowerCase())
    .map((l) => sponsor.interface.parseLog(l))
    .filter((e) => e?.name === name)
    .reduce((a, e) => a + e.args[key], 0n);
