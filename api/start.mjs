// POST /api/start {"address": "0x..."}: onboard one fresh demo wallet. Sends it the gas for a single
// activation tx and enrolls it in CreditSponsor. The key here is an enroller only: it cannot touch the
// vault, the policy or ownership, and it holds a few thousandths of a testnet PROS.
import { ethers } from "ethers";

const SPONSOR = "0x3492C55C33994A2303295374eB4D0EBE09B64833";
const GAME = "0x9805D6c8E3866dD7b5b7C631a71F3E46FD51154f";
const PRICE = 2_000_000_000n;
const ACTIVATION = 21_000n * PRICE; // the page spends exactly this, leaving the wallet at 0 PROS
const PER_IP = 5; // per hour
// shortcut: in-memory counter, resets when the function restarts; the enroller's small balance is the hard cap.
// Use a shared store if this ever guards more than demo money.
const hits = new Map();

const provider = new ethers.JsonRpcProvider(process.env.PHAROS_RPC_URL || "https://atlantic.dplabs-internal.com", 688689, { staticNetwork: true });
const sponsor = new ethers.Contract(SPONSOR, ["function enroll(address,bool)", "function enrolled(address) view returns (bool)"], provider);

export default async function handler(req, res) {
  const fail = (code, error) => res.status(code).json({ error });
  if (req.method !== "POST") return fail(405, "POST only");
  if (!process.env.PRIVATE_KEY_ENROLLER) return fail(503, "The demo is not configured.");
  const raw = req.body?.address;
  if (typeof raw !== "string" || !ethers.isAddress(raw)) return fail(400, "Send a wallet address.");
  const address = ethers.getAddress(raw);

  const ip = String(req.headers["x-forwarded-for"] || "local").split(",")[0].trim();
  const now = Date.now();
  const recent = (hits.get(ip) || []).filter((t) => now - t < 3_600_000);
  if (recent.length >= PER_IP) return fail(429, "You have started several demo wallets this hour. Please try again later.");
  hits.set(ip, [...recent, now]);

  try {
    const signer = new ethers.Wallet(process.env.PRIVATE_KEY_ENROLLER, provider);
    const [nonce, balance, enrolled, pot, funds] = await Promise.all([
      provider.getTransactionCount(address), provider.getBalance(address), sponsor.enrolled(address), provider.getBalance(GAME), provider.getBalance(signer.address),
    ]);
    if (nonce !== 0 || balance !== 0n || enrolled) return fail(409, "This demo only onboards brand-new wallets.");
    if (pot < ethers.parseEther("0.001")) return fail(503, "The demo game has paid out its whole reward pot.");
    if (funds < ethers.parseEther("0.001")) return fail(503, "The demo has used up its onboarding budget.");

    const next = await provider.getTransactionCount(signer.address, "pending");
    const fees = { gasPrice: PRICE, type: 0 };
    const [fund, enroll] = await Promise.all([
      signer.sendTransaction({ to: address, value: ACTIVATION, gasLimit: 21_000n, nonce: next, ...fees }),
      sponsor.connect(signer).enroll(address, true, { gasLimit: 100_000n, nonce: next + 1, ...fees }),
    ]);
    await Promise.all([fund.wait(), enroll.wait()]);
    res.status(200).json({ fundTx: fund.hash, enrollTx: enroll.hash, activationGasPrice: String(PRICE) });
  } catch (e) {
    console.error(e);
    fail(502, "Pharos Atlantic did not accept the onboarding transactions. Please try again.");
  }
}
