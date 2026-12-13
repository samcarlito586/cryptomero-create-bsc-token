// SPDX-License-Identifier: MIT
pragma solidity 0.8.19;

interface IMFactory {
    function getPair(address tokenA, address tokenB) external view returns (address pair);
    function createPair(address tokenA, address tokenB) external returns (address pair);
}

interface IMRouter {
    function factory() external view returns (address);
    function WETH() external view returns (address);
    function addLiquidityETH(
        address token,
        uint amountTokenDesired,
        uint amountTokenMin,
        uint amountETHMin,
        address to,
        uint deadline
    ) external payable returns (uint amountToken, uint amountETH, uint liquidity);
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint amountIn,
        uint amountOutMin,
        address[] calldata path,
        address to,
        uint deadline
    ) external;
}

interface IMPair {
    function totalSupply() external view returns (uint256);
    function mint(address to) external returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
}

interface IMWrapped {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
}

interface IMLocker {
    function lock(address owner, address token, bool isLpToken, uint256 amount, uint256 unlockDate, string memory description) external returns (uint256);
}

/**
 * CTB Token (multi) : BEP20 dont les droits sont choisis au deploiement.
 *
 * Le parametre `config` porte, en bits (bit 0 = poids faible) :
 *   bits 0-7     droits : 1 mintable, 2 burnable, 4 pausable, 8 blacklist,
 *                16 limites, 32 trading verrouille, 64 taxe, 128 dividendes
 *   bits 8-23    taxe achat (points de base)
 *   bits 24-39   taxe vente
 *   bits 40-55   taxe transfert
 *   bits 56-71   part de la taxe pour la liquidite automatique
 *   bits 72-87   part brulee
 *   bits 88-103  part redistribuee en BNB aux detenteurs
 *   bits 104-119 seuil de reconversion (points de base de l'offre)
 *
 * Le parametre `limits` porte sur 128 bits bas le plafond par transaction
 * et sur 128 bits hauts le plafond par portefeuille (0 = aucune limite).
 *
 * Paiements (`payouts`) : adresse sur 160 bits bas, montant en wei sur
 * 96 bits hauts. La valeur envoyee doit etre exactement leur somme : le
 * service est paye dans la transaction de creation, ou rien ne se passe.
 *
 * La taxe s'accumule sur le contrat ; a une vente, AVANT que les jetons du
 * vendeur n'entrent dans la paire, une part est brulee, une part ajoutee a
 * la liquidite (LP brule), une part reversee en BNB aux detenteurs (claim),
 * le reste envoye en BNB au portefeuille des taxes.
 */
contract CTBMulti {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event TradingEnabled();
    event TaxesUpdated(uint16 buy, uint16 sell, uint16 transferTax);
    event SplitUpdated(uint16 liq, uint16 burn, uint16 reflect);
    event BlacklistUpdated(address indexed account, bool value);
    event LimitsUpdated(uint256 maxTx, uint256 maxWallet);
    event DividendsDistributed(uint256 bnbAmount);
    event DividendWithdrawn(address indexed to, uint256 amount);
    event MarketOpened(address indexed pair, uint256 tokens, uint256 bnb, uint256 liquidity, uint8 lpMode);

    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    string private _name;
    string private _symbol;
    uint8 private immutable _decimals;

    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;

    address public owner;
    address public immutable launcher;
    bool public marketOpened;

    modifier onlyOwner() {
        require(msg.sender == owner, "CTB: not owner");
        _;
    }

    bool public immutable mintable;
    bool public immutable burnable;
    bool public immutable pausable;
    bool public immutable blacklistOn;
    bool public immutable limitsOn;
    bool public immutable tradingLocked;
    bool public immutable taxOn;
    bool public immutable reflectOn;

    bool public paused;
    bool public tradingEnabled;
    mapping(address => bool) public blacklisted;
    uint256 public maxTxAmount;
    uint256 public maxWalletAmount;
    mapping(address => bool) public limitExempt;
    mapping(address => bool) public feeExempt;

    uint16 public constant MAX_TAX_BPS = 2500;
    uint16 public buyTaxBps;
    uint16 public sellTaxBps;
    uint16 public transferTaxBps;
    uint16 public liqShareBps;
    uint16 public burnShareBps;
    uint16 public reflectShareBps;
    address public taxWallet;

    IMRouter public immutable router;
    address public immutable wbnb;
    IMFactory public immutable factory;
    address public pair;
    uint256 public swapThreshold;
    bool private _inSwap;
    modifier lockSwap() {
        require(!_inSwap, "CTB: swapping");
        _inSwap = true;
        _;
        _inSwap = false;
    }

    uint256 private constant MAG = 1e36;
    uint256 public magnifiedDividendPerShare;
    mapping(address => int256) public withdrawnDividends;
    uint256 public totalDividendsDistributed;

    constructor(
        string memory name_,
        string memory symbol_,
        uint8 decimals_,
        uint256 totalSupply_,
        address[] memory recipients,
        uint256[] memory amounts,
        uint256 config,
        uint256[] memory payouts,
        address taxWallet_,
        uint256 limits,
        address router_
    ) payable {
        require(totalSupply_ > 0, "CTB: supply");
        require(router_ != address(0), "CTB: dex");
        require(recipients.length == amounts.length, "CTB: lists");
        router = IMRouter(router_);
        factory = IMFactory(IMRouter(router_).factory());
        wbnb = IMRouter(router_).WETH();
        launcher = msg.sender;

        mintable = (config & 1) != 0;
        burnable = (config & (1 << 1)) != 0;
        pausable = (config & (1 << 2)) != 0;
        blacklistOn = (config & (1 << 3)) != 0;
        limitsOn = (config & (1 << 4)) != 0;
        tradingLocked = (config & (1 << 5)) != 0;
        taxOn = (config & (1 << 6)) != 0;
        reflectOn = (config & (1 << 7)) != 0;
        tradingEnabled = (config & (1 << 5)) == 0;

        buyTaxBps = uint16((config >> 8) & 0xFFFF);
        sellTaxBps = uint16((config >> 24) & 0xFFFF);
        transferTaxBps = uint16((config >> 40) & 0xFFFF);
        liqShareBps = uint16((config >> 56) & 0xFFFF);
        burnShareBps = uint16((config >> 72) & 0xFFFF);
        reflectShareBps = uint16((config >> 88) & 0xFFFF);
        swapThreshold = totalSupply_ / 10000 * uint256(uint16((config >> 104) & 0xFFFF));

        require(buyTaxBps <= MAX_TAX_BPS && sellTaxBps <= MAX_TAX_BPS && transferTaxBps <= MAX_TAX_BPS, "CTB: tax");
        require(uint256(liqShareBps) + burnShareBps + reflectShareBps <= 10000, "CTB: split");

        taxWallet = taxWallet_;
        maxTxAmount = limits & ((1 << 128) - 1);
        maxWalletAmount = (limits >> 128) & ((1 << 128) - 1);

        _name = name_;
        _symbol = symbol_;
        _decimals = decimals_;

        owner = msg.sender;
        emit OwnershipTransferred(address(0), msg.sender);

        require(_pay(payouts) == msg.value, "CTB: value");

        uint256 total = 0;
        for (uint256 i = 0; i < recipients.length; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) {
                continue;
            }
            require(recipients[i] != address(0), "CTB: recipient");
            total += amount;
            _balances[recipients[i]] += amount;
            _adjustDividends(recipients[i], int256(amount));
            emit Transfer(address(0), recipients[i], amount);
        }
        require(total > 0, "CTB: supply");
        _totalSupply = total;

        // Le contrat revend lui-meme sa taxe : le router doit pouvoir la prelever.
        _allowances[address(this)][router_] = type(uint256).max;

        feeExempt[msg.sender] = true;
        limitExempt[msg.sender] = true;
        feeExempt[address(this)] = true;
        limitExempt[address(this)] = true;
    }

    receive() external payable {}

    // ------------------------------------------------------------------
    // ERC20
    // ------------------------------------------------------------------

    function name() external view returns (string memory) {
        return _name;
    }

    function symbol() external view returns (string memory) {
        return _symbol;
    }

    function decimals() external view returns (uint8) {
        return _decimals;
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function allowance(address owner_, address spender) external view returns (uint256) {
        return _allowances[owner_][spender];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _update(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = _allowances[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= amount, "CTB: allowance");
            _allowances[from][msg.sender] = allowed - amount;
        }
        _update(from, to, amount);
        return true;
    }

    // ------------------------------------------------------------------
    // Ouverture du marche : une transaction, une seule fois, par le createur
    // ------------------------------------------------------------------

    /**
     * lpMode : 0 = LP garde par le createur, 1 = LP brule, 2 = LP verrouille
     * chez `locker` (PinkLock) jusqu'a `unlockDate`, au nom du createur.
     */
    function openMarket(
        address router_,
        uint256 tokenAmount,
        uint8 lpMode,
        address locker,
        uint256 unlockDate,
        uint256[] calldata payouts
    ) external payable returns (address pairAddress, uint256 liquidity) {
        require(msg.sender == launcher, "CTB: launcher");
        require(!marketOpened, "CTB: market open");
        require(router_ == address(router), "CTB: dex");
        require(tokenAmount > 0 && lpMode <= 2, "CTB: market args");
        marketOpened = true;

        uint256 bnb = _netValue(payouts);
        pairAddress = _pairFor();
        _move(msg.sender, pairAddress, tokenAmount);
        liquidity = _fill(pairAddress, bnb, lpMode);
        if (lpMode == 2) {
            _lock(pairAddress, locker, liquidity, unlockDate);
        }
        emit MarketOpened(pairAddress, tokenAmount, bnb, liquidity, lpMode);
    }

    function _netValue(uint256[] calldata payouts) private returns (uint256) {
        uint256 fees = _pay(payouts);
        require(msg.value > fees, "CTB: bnb");
        return msg.value - fees;
    }

    function _pairFor() private returns (address p) {
        p = factory.getPair(address(this), wbnb);
        if (p == address(0)) {
            p = factory.createPair(address(this), wbnb);
        }
        require(IMPair(p).totalSupply() == 0, "CTB: pool exists");
        pair = p;
    }

    function _fill(address p, uint256 bnb, uint8 lpMode) private returns (uint256) {
        IMWrapped(wbnb).deposit{value: bnb}();
        require(IMWrapped(wbnb).transfer(p, bnb), "CTB: wbnb");
        return IMPair(p).mint(lpMode == 1 ? DEAD : (lpMode == 2 ? address(this) : msg.sender));
    }

    function _lock(address p, address locker, uint256 liquidity, uint256 unlockDate) private {
        require(locker != address(0) && unlockDate > block.timestamp, "CTB: lock");
        require(IMPair(p).approve(locker, liquidity), "CTB: lp approve");
        IMLocker(locker).lock(msg.sender, p, true, liquidity, unlockDate, "Cryptomero liquidity lock");
    }

    // ------------------------------------------------------------------
    // Proprietaire
    // ------------------------------------------------------------------

    function renounceOwnership() external onlyOwner {
        emit OwnershipTransferred(owner, address(0));
        owner = address(0);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "CTB: zero");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
        feeExempt[newOwner] = true;
        limitExempt[newOwner] = true;
    }

    function mint(address to, uint256 amount) external onlyOwner {
        require(mintable, "CTB: no mint");
        _update(address(0), to, amount);
    }

    function burn(uint256 amount) external {
        require(burnable, "CTB: no burn");
        _update(msg.sender, address(0), amount);
    }

    function burnFrom(address from, uint256 amount) external {
        require(burnable, "CTB: no burn");
        uint256 allowed = _allowances[from][msg.sender];
        require(allowed >= amount, "CTB: allowance");
        _allowances[from][msg.sender] = allowed - amount;
        _update(from, address(0), amount);
    }

    function pause() external onlyOwner {
        require(pausable, "CTB: no pause");
        paused = true;
    }

    function unpause() external onlyOwner {
        require(pausable, "CTB: no pause");
        paused = false;
    }

    function enableTrading() external onlyOwner {
        require(tradingLocked && !tradingEnabled, "CTB: trading");
        tradingEnabled = true;
        emit TradingEnabled();
    }

    function setBlacklist(address account, bool value) external onlyOwner {
        require(blacklistOn, "CTB: no blacklist");
        blacklisted[account] = value;
        emit BlacklistUpdated(account, value);
    }

    function setTaxes(uint16 buy, uint16 sell, uint16 transferTax) external onlyOwner {
        require(taxOn, "CTB: no tax");
        require(buy <= MAX_TAX_BPS && sell <= MAX_TAX_BPS && transferTax <= MAX_TAX_BPS, "CTB: tax");
        buyTaxBps = buy;
        sellTaxBps = sell;
        transferTaxBps = transferTax;
        emit TaxesUpdated(buy, sell, transferTax);
    }

    function setSplit(uint16 liq, uint16 burnPart, uint16 reflect) external onlyOwner {
        require(taxOn, "CTB: no tax");
        require(uint256(liq) + burnPart + reflect <= 10000, "CTB: split");
        liqShareBps = liq;
        burnShareBps = burnPart;
        reflectShareBps = reflect;
        emit SplitUpdated(liq, burnPart, reflect);
    }

    function setTaxWallet(address account) external onlyOwner {
        require(taxOn, "CTB: no tax");
        taxWallet = account;
    }

    function setMaxTx(uint256 amount) external onlyOwner {
        require(limitsOn, "CTB: no limits");
        maxTxAmount = amount;
        emit LimitsUpdated(maxTxAmount, maxWalletAmount);
    }

    function setMaxWallet(uint256 amount) external onlyOwner {
        require(limitsOn, "CTB: no limits");
        maxWalletAmount = amount;
        emit LimitsUpdated(maxTxAmount, maxWalletAmount);
    }

    function setLimitExempt(address account, bool value) external onlyOwner {
        limitExempt[account] = value;
    }

    function setFeeExempt(address account, bool value) external onlyOwner {
        feeExempt[account] = value;
    }

    function setSwapThreshold(uint256 amount) external onlyOwner {
        swapThreshold = amount;
    }

    function updatePair() public {
        if (pair == address(0)) {
            pair = factory.getPair(address(this), wbnb);
        }
    }

    // ------------------------------------------------------------------
    // Dividendes (BNB), repartis selon les soldes des detenteurs
    // ------------------------------------------------------------------

    function distributable(address account) public view returns (uint256) {
        int256 accumule = int256(_balances[account] * magnifiedDividendPerShare / MAG) - withdrawnDividends[account];
        if (accumule <= 0) {
            return 0;
        }
        uint256 solde = address(this).balance;
        uint256 montant = uint256(accumule);
        return montant > solde ? solde : montant;
    }

    function claim() external {
        require(reflectOn, "CTB: no reflect");
        uint256 montant = distributable(msg.sender);
        require(montant > 0, "CTB: nothing");
        withdrawnDividends[msg.sender] += int256(montant);
        (bool ok, ) = msg.sender.call{value: montant}("");
        require(ok, "CTB: claim");
        emit DividendWithdrawn(msg.sender, montant);
    }

    function _adjustDividends(address account, int256 delta) internal {
        if (!reflectOn || delta == 0) {
            return;
        }
        if (delta > 0) {
            withdrawnDividends[account] += int256(magnifiedDividendPerShare * uint256(delta) / MAG);
        } else {
            withdrawnDividends[account] -= int256(magnifiedDividendPerShare * uint256(-delta) / MAG);
        }
    }

    /** Les jetons qui touchent des dividendes : ni la paire, ni le contrat, ni l'adresse morte. */
    function _eligibleSupply() internal view returns (uint256) {
        uint256 exclus = _balances[address(this)] + _balances[DEAD];
        if (pair != address(0)) {
            exclus += _balances[pair];
        }
        return exclus >= _totalSupply ? 0 : _totalSupply - exclus;
    }

    // ------------------------------------------------------------------
    // Mouvements
    // ------------------------------------------------------------------

    /** Mouvement interne, sans taxe ni limite (ouverture du marche). */
    function _move(address from, address to, uint256 amount) internal {
        uint256 solde = _balances[from];
        require(solde >= amount, "CTB: balance");
        _balances[from] = solde - amount;
        _balances[to] += amount;
        _adjustDividends(from, -int256(amount));
        _adjustDividends(to, int256(amount));
        emit Transfer(from, to, amount);
    }

    function _update(address from, address to, uint256 amount) internal {
        if (from == address(0)) {
            _balances[to] += amount;
            _totalSupply += amount;
            _adjustDividends(to, int256(amount));
            emit Transfer(from, to, amount);
            return;
        }
        if (to == address(0)) {
            uint256 soldeBrulable = _balances[from];
            require(soldeBrulable >= amount, "CTB: balance");
            _balances[from] = soldeBrulable - amount;
            _totalSupply -= amount;
            _adjustDividends(from, -int256(amount));
            emit Transfer(from, to, amount);
            return;
        }

        if (pausable) {
            require(!paused || from == owner, "CTB: paused");
        }
        if (blacklistOn) {
            require(!blacklisted[from] && !blacklisted[to], "CTB: blacklisted");
        }
        if (tradingLocked && !tradingEnabled) {
            require(from == owner || to == owner || from == address(this), "CTB: trading");
        }
        if (pair == address(0)) {
            updatePair();
        }
        bool isBuy = pair != address(0) && from == pair;
        bool isSell = pair != address(0) && to == pair;

        // Reconversion de la taxe AVANT que les jetons du vendeur n'entrent
        // dans la paire : sinon le contrat toucherait aussi leur BNB.
        if (taxOn && isSell && !_inSwap && from != address(this) && swapThreshold > 0 && _balances[address(this)] >= swapThreshold) {
            _swapBack();
        }

        if (limitsOn && !limitExempt[from] && !limitExempt[to] && from != address(this) && to != address(this)) {
            if (maxTxAmount > 0) {
                require(amount <= maxTxAmount, "CTB: max tx");
            }
            if (maxWalletAmount > 0 && !isSell) {
                require(_balances[to] + amount <= maxWalletAmount, "CTB: max wallet");
            }
        }

        uint16 taxBps = 0;
        if (taxOn && !_inSwap && !feeExempt[from] && !feeExempt[to]) {
            if (isBuy) {
                taxBps = buyTaxBps;
            } else if (isSell) {
                taxBps = sellTaxBps;
            } else {
                taxBps = transferTaxBps;
            }
        }

        uint256 solde = _balances[from];
        require(solde >= amount, "CTB: balance");
        uint256 taxe = amount * taxBps / 10000;
        uint256 net = amount - taxe;
        _balances[from] = solde - amount;
        _adjustDividends(from, -int256(amount));
        if (taxe > 0) {
            _balances[address(this)] += taxe;
            _adjustDividends(address(this), int256(taxe));
            emit Transfer(from, address(this), taxe);
        }
        _balances[to] += net;
        _adjustDividends(to, int256(net));
        emit Transfer(from, to, net);
    }

    // ------------------------------------------------------------------
    // Reconversion de la taxe : burn, liquidite, dividendes, portefeuille
    // ------------------------------------------------------------------

    function _swapBack() internal lockSwap {
        uint256 solde = _balances[address(this)];
        uint256 plafond = swapThreshold * 10;
        if (plafond > 0 && solde > plafond) {
            solde = plafond;
        }
        if (solde == 0 || pair == address(0)) {
            return;
        }

        uint256 pourBurn = solde * burnShareBps / 10000;
        uint256 pourLiq = solde * liqShareBps / 10000;
        uint256 pourReflect = reflectOn ? solde * reflectShareBps / 10000 : 0;
        uint256 gardeLiq = pourLiq / 2;

        if (pourBurn > 0) {
            _balances[address(this)] -= pourBurn;
            _totalSupply -= pourBurn;
            _adjustDividends(address(this), -int256(pourBurn));
            emit Transfer(address(this), address(0), pourBurn);
        }

        uint256 aSwapper = solde - pourBurn - gardeLiq;
        if (aSwapper == 0) {
            return;
        }
        address[] memory chemin = new address[](2);
        chemin[0] = address(this);
        chemin[1] = wbnb;
        uint256 avant = address(this).balance;
        try router.swapExactTokensForETHSupportingFeeOnTransferTokens(aSwapper, 0, chemin, address(this), block.timestamp) {
        } catch {
            return;
        }
        uint256 bnb = address(this).balance - avant;
        if (bnb == 0) {
            return;
        }

        uint256 bnbLiq = gardeLiq > 0 ? bnb * (pourLiq - gardeLiq) / aSwapper : 0;
        uint256 bnbReflect = pourReflect > 0 ? bnb * pourReflect / aSwapper : 0;
        if (bnbLiq + bnbReflect > bnb) {
            bnbLiq = 0;
            bnbReflect = 0;
        }

        if (bnbReflect > 0) {
            uint256 eligible = _eligibleSupply();
            // Pas de redistribution sur une base minuscule (debordement) :
            // la part rejoint alors le portefeuille des taxes.
            if (eligible > 0 && eligible >= _totalSupply / 1000000) {
                magnifiedDividendPerShare += bnbReflect * MAG / eligible;
                totalDividendsDistributed += bnbReflect;
                bnb -= bnbReflect;
                emit DividendsDistributed(bnbReflect);
            }
        }

        if (bnbLiq > 0 && gardeLiq > 0) {
            try router.addLiquidityETH{value: bnbLiq}(address(this), gardeLiq, 0, 0, DEAD, block.timestamp) returns (uint, uint amountETH, uint) {
                bnb -= amountETH;
            } catch {
                // Liquidite impossible : le BNB part au portefeuille des taxes.
            }
        }

        if (bnb > 0 && taxWallet != address(0)) {
            (bool ok, ) = taxWallet.call{value: bnb}("");
            ok;
        }
    }

    /** Verse chaque part ; une part refusee (hors la premiere) revient a la premiere. */
    function _pay(uint256[] memory payouts) private returns (uint256 total) {
        address first;
        uint256 refused;
        for (uint256 i = 0; i < payouts.length; i++) {
            address to = address(uint160(payouts[i]));
            uint256 amount = payouts[i] >> 160;
            if (amount == 0) {
                continue;
            }
            require(to != address(0), "CTB: payee");
            total += amount;
            if (first == address(0)) {
                first = to;
                (bool okFirst, ) = to.call{value: amount}("");
                require(okFirst, "CTB: fee");
            } else {
                (bool ok, ) = to.call{value: amount, gas: 50000}("");
                if (!ok) {
                    refused += amount;
                }
            }
        }
        if (refused > 0) {
            (bool okBack, ) = first.call{value: refused}("");
            require(okBack, "CTB: fee");
        }
    }
}
