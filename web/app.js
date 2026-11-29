// EscrowPay demo UI — plain ethers v6 + MetaMask, no build step.
// Aevum notes: no WebSocket RPC (poll over HTTPS), eth_getLogs max 1,000 blocks
// per query, legacy transactions not needed here (MetaMask picks the type).
"use strict";

const ESCROW_ABI = [
  "function createEscrow(address payee, uint256 amount, uint256 deadline, string memo) returns (uint256)",
  "function fund(uint256 id, uint256 amount)",
  "function fundWithPermit(uint256 id, uint256 amount, uint256 permitDeadline, uint8 v, bytes32 r, bytes32 s)",
  "function release(uint256 id, uint256 amount)",
  "function releaseAll(uint256 id)",
  "function cancel(uint256 id)",
  "function refund(uint256 id)",
  "function escrowCount() view returns (uint256)",
  "function getEscrow(uint256 id) view returns (tuple(address payer, address payee, uint256 amount, uint256 funded, uint256 released, uint256 deadline, string memo, uint8 status))",
  "function remainingToFund(uint256 id) view returns (uint256)",
  "function unreleased(uint256 id) view returns (uint256)",
  "event EscrowCreated(uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, uint256 deadline, string memo)",
];
const ERC20_ABI = [
  "function balanceOf(address) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s)",
  "function nonces(address) view returns (uint256)",
  "function DOMAIN_SEPARATOR() view returns (bytes32)",
  "function decimals() view returns (uint8)",
];
const STATUS = ["Created", "Active", "Completed", "Cancelled", "Refunded"];

let provider, signer, account, escrow, token;

const $ = (id) => document.getElementById(id);
function log(msg) { $("status").textContent = msg; }
function toUnits(str) { return ethers.parseUnits(String(str), CONFIG.tusd8Decimals); }
function fromUnits(v) { return ethers.formatUnits(v, CONFIG.tusd8Decimals); }

async function ensureNetwork() {
  const net = await provider.getNetwork();
  if (Number(net.chainId) === CONFIG.chainId) return;
  try {
    await window.ethereum.request({ method: "wallet_switchEthereumChain", params: [{ chainId: CONFIG.chainIdHex }] });
  } catch (e) {
    if (e.code === 4902) {
      await window.ethereum.request({
        method: "wallet_addEthereumChain",
        params: [{
          chainId: CONFIG.chainIdHex, chainName: CONFIG.chainName,
          nativeCurrency: { name: "tQDAY", symbol: "tQDAY", decimals: 18 },
          rpcUrls: [CONFIG.rpcUrl], blockExplorerUrls: [CONFIG.explorer],
        }],
      });
    } else throw e;
  }
}

async function connect() {
  if (!window.ethereum) { log("MetaMask not found — install it to use this demo."); return; }
  provider = new ethers.BrowserProvider(window.ethereum);
  await provider.send("eth_requestAccounts", []);
  await ensureNetwork();
  signer = await provider.getSigner();
  account = await signer.getAddress();
  $("account").textContent = "Connected: " + account;
  token = new ethers.Contract(CONFIG.tusd8, ERC20_ABI, signer);
  if (CONFIG.escrowAddress) {
    escrow = new ethers.Contract(CONFIG.escrowAddress, ESCROW_ABI, signer);
    $("contractLine").innerHTML = 'Contract: <a href="' + CONFIG.explorer + "/address/" + CONFIG.escrowAddress + '" target="_blank" rel="noopener">' + CONFIG.escrowAddress + "</a>";
  } else {
    $("contractLine").textContent = "Contract: not deployed yet — see README.";
  }
  await refreshBalance();
  await refreshList();
  log("Connected on Aevum testnet (chain 44005).");
}

async function refreshBalance() {
  if (!token || !account) return;
  $("balance").textContent = fromUnits(await token.balanceOf(account)) + " tUSD8";
}

async function refreshList() {
  if (!escrow) { $("escrowRows").innerHTML = '<tr><td colspan="6">Deploy the contract first (see README).</td></tr>'; return; }
  const count = Number(await escrow.escrowCount());
  let html = "";
  for (let i = 0; i < count; i++) {
    const e = await escrow.getEscrow(i);
    html += "<tr><td>" + i + "</td><td>" + e.payee.slice(0, 10) + "…</td><td>" + fromUnits(e.amount) + "</td><td>" + fromUnits(e.funded) + "</td><td>" + fromUnits(e.released) + "</td><td>" + STATUS[e.status] + "</td></tr>";
  }
  $("escrowRows").innerHTML = html || '<tr><td colspan="6">No escrows yet.</td></tr>';
}

async function createEscrow() {
  const payee = $("payee").value.trim();
  const amount = toUnits($("amount").value.trim());
  const deadline = Math.floor(Date.now() / 1000) + Number($("days").value) * 86400;
  const memo = $("memo").value.trim() || "Escrowed work";
  log("Creating escrow…");
  const tx = await escrow.createEscrow(payee, amount, deadline, memo);
  const rc = await tx.wait();
  log("Escrow created. Tx: " + rc.hash + "\n" + CONFIG.explorer + "/tx/" + rc.hash);
  await refreshList();
}

async function fund(usePermit) {
  const id = Number($("escrowId").value);
  const amount = toUnits($("opAmount").value.trim());
  if (usePermit) {
    const permitDeadline = Math.floor(Date.now() / 1000) + 3600;
    const nonce = await token.nonces(account);
    const domain = {
      name: "tUSD8", version: "2",
      chainId: CONFIG.chainId, verifyingContract: CONFIG.tusd8,
    };
    const types = { Permit: [
      { name: "owner", type: "address" }, { name: "spender", type: "address" },
      { name: "value", type: "uint256" }, { name: "nonce", type: "uint256" },
      { name: "deadline", type: "uint256" },
    ] };
    const sig = await signer.signTypedData(domain, types, {
      owner: account, spender: CONFIG.escrowAddress, value: amount, nonce, deadline: permitDeadline,
    });
    const { v, r, s } = ethers.Signature.from(sig);
    log("Funding with permit…");
    const tx = await escrow.fundWithPermit(id, amount, permitDeadline, v, r, s);
    const rc = await tx.wait();
    log("Funded via permit. Tx: " + rc.hash);
  } else {
    log("Approving tUSD8…");
    const allow = await token.allowance(account, CONFIG.escrowAddress);
    if (allow < amount) {
      const atx = await token.approve(CONFIG.escrowAddress, amount);
      await atx.wait();
    }
    log("Funding escrow…");
    const tx = await escrow.fund(id, amount);
    const rc = await tx.wait();
    log("Funded. Tx: " + rc.hash);
  }
  await refreshBalance(); await refreshList();
}

async function release() {
  const id = Number($("escrowId").value);
  const amount = toUnits($("opAmount").value.trim());
  log("Releasing…");
  const tx = await escrow.release(id, amount);
  const rc = await tx.wait();
  log("Released. Tx: " + rc.hash);
  await refreshBalance(); await refreshList();
}

async function cancel() {
  const id = Number($("escrowId").value);
  log("Cancelling…");
  const tx = await escrow.cancel(id);
  const rc = await tx.wait();
  log("Cancelled (funds refunded). Tx: " + rc.hash);
  await refreshBalance(); await refreshList();
}

async function refund() {
  const id = Number($("escrowId").value);
  log("Refunding…");
  const tx = await escrow.refund(id);
  const rc = await tx.wait();
  log("Refunded. Tx: " + rc.hash);
  await refreshBalance(); await refreshList();
}

$("connectBtn").addEventListener("click", () => connect().catch((e) => log("Error: " + (e.reason || e.message))));
$("createBtn").addEventListener("click", () => createEscrow().catch((e) => log("Error: " + (e.reason || e.message))));
$("fundBtn").addEventListener("click", () => fund(false).catch((e) => log("Error: " + (e.reason || e.message))));
$("fundPermitBtn").addEventListener("click", () => fund(true).catch((e) => log("Error: " + (e.reason || e.message))));
$("releaseBtn").addEventListener("click", () => release().catch((e) => log("Error: " + (e.reason || e.message))));
$("cancelBtn").addEventListener("click", () => cancel().catch((e) => log("Error: " + (e.reason || e.message))));
$("refundBtn").addEventListener("click", () => refund().catch((e) => log("Error: " + (e.reason || e.message))));
$("refreshBtn").addEventListener("click", () => { refreshBalance(); refreshList(); });
