// SPDX-License-Identifier: MIT
pragma solidity 0.8.19;

interface ICTBRouter {
    function factory() external view returns (address);
    function WETH() external view returns (address);
}

interface ICTBFactory {
    function getPair(address tokenA, address tokenB) external view returns (address);
    function createPair(address tokenA, address tokenB) external returns (address);
}

interface ICTBPair {
    function totalSupply() external view returns (uint256);
    function mint(address to) external returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
}

interface ICTBWrapped {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
}

interface ICTBLocker {
    function lock(address owner, address token, bool isLpToken, uint256 amount, uint256 unlockDate, string memory description) external returns (uint256);
}

/**
 * CTB Token (standard) : BEP20 a offre fixe, sans aucun droit special.
 *
 * Aucun owner, aucun mint, aucun gel, aucune taxe. Le seul geste reserve
 * au createur est l'ouverture du marche, une seule fois.
 *
 * Paiements : chaque element de `payouts` porte une adresse (160 bits bas)
 * et un montant en wei (96 bits hauts). Le constructeur exige que la
 * valeur envoyee soit exactement la somme des montants : le service est
 * paye dans la transaction de creation, ou rien ne se passe. Le premier
 * beneficiaire est le site ; si un autre (l'affilie) refuse le paiement,
 * sa part revient au premier.
 *
 * openMarket() ouvre le marche PancakeSwap V2 en une transaction : frais
 * du service, paire WBNB, liquidite, puis LP garde, brule ou verrouille
 * chez PinkLock au nom du createur.
 */
contract CTBToken {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event MarketOpened(address indexed pair, uint256 tokens, uint256 bnb, uint256 liquidity, uint8 lpMode);

    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    string private _name;
    string private _symbol;
    uint8 private immutable _decimals;

    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;

    address public immutable launcher;
    bool public marketOpened;

    constructor(
        string memory name_,
        string memory symbol_,
        uint8 decimals_,
        uint256[] memory payouts,
        address[] memory recipients,
        uint256[] memory amounts
    ) payable {
        _name = name_;
        _symbol = symbol_;
        _decimals = decimals_;
        launcher = msg.sender;

        require(recipients.length == amounts.length, "CTB: lists");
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
            emit Transfer(address(0), recipients[i], amount);
        }
        require(total > 0, "CTB: supply");
        _totalSupply = total;
    }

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

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function allowance(address owner_, address spender) external view returns (uint256) {
        return _allowances[owner_][spender];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = _allowances[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= amount, "CTB: allowance");
            _allowances[from][msg.sender] = allowed - amount;
        }
        _transfer(from, to, amount);
        return true;
    }

    /**
     * Ouvre le marche PancakeSwap V2, une seule fois, par le createur.
     * lpMode : 0 = LP garde par le createur, 1 = LP brule, 2 = LP verrouille
     * chez `locker` (PinkLock) jusqu'a `unlockDate`, au nom du createur.
     */
    function openMarket(
        address router,
        uint256 tokenAmount,
        uint8 lpMode,
        address locker,
        uint256 unlockDate,
        uint256[] calldata payouts
    ) external payable returns (address pair, uint256 liquidity) {
        require(msg.sender == launcher, "CTB: launcher");
        require(!marketOpened, "CTB: market open");
        require(tokenAmount > 0 && lpMode <= 2, "CTB: market args");
        marketOpened = true;

        uint256 bnb = _netValue(payouts);
        address wbnb;
        (pair, wbnb) = _pairFor(router);
        _transfer(msg.sender, pair, tokenAmount);
        liquidity = _fill(pair, wbnb, bnb, lpMode);
        if (lpMode == 2) {
            _lock(pair, locker, liquidity, unlockDate);
        }
        emit MarketOpened(pair, tokenAmount, bnb, liquidity, lpMode);
    }

    /** Paie les frais et renvoie le BNB destine a la liquidite. */
    function _netValue(uint256[] calldata payouts) private returns (uint256) {
        uint256 fees = _pay(payouts);
        require(msg.value > fees, "CTB: bnb");
        return msg.value - fees;
    }

    /** La paire token/WBNB, creee au besoin ; elle doit etre vide. */
    function _pairFor(address router) private returns (address pair, address wbnb) {
        wbnb = ICTBRouter(router).WETH();
        address factory = ICTBRouter(router).factory();
        pair = ICTBFactory(factory).getPair(address(this), wbnb);
        if (pair == address(0)) {
            pair = ICTBFactory(factory).createPair(address(this), wbnb);
        }
        require(ICTBPair(pair).totalSupply() == 0, "CTB: pool exists");
    }

    /** Apporte le BNB (en WBNB) et frappe le LP vers sa destination. */
    function _fill(address pair, address wbnb, uint256 bnb, uint8 lpMode) private returns (uint256) {
        ICTBWrapped(wbnb).deposit{value: bnb}();
        require(ICTBWrapped(wbnb).transfer(pair, bnb), "CTB: wbnb");
        return ICTBPair(pair).mint(lpMode == 1 ? DEAD : (lpMode == 2 ? address(this) : msg.sender));
    }

    /** Verrouille le LP chez PinkLock, au nom du createur. */
    function _lock(address pair, address locker, uint256 liquidity, uint256 unlockDate) private {
        require(locker != address(0) && unlockDate > block.timestamp, "CTB: lock");
        require(ICTBPair(pair).approve(locker, liquidity), "CTB: lp approve");
        ICTBLocker(locker).lock(msg.sender, pair, true, liquidity, unlockDate, "Cryptomero liquidity lock");
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(from != address(0), "CTB: from zero");
        require(to != address(0), "CTB: to zero");
        uint256 balance = _balances[from];
        require(balance >= amount, "CTB: balance");
        _balances[from] = balance - amount;
        _balances[to] += amount;
        emit Transfer(from, to, amount);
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
