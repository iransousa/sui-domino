/// AchievementNFT - Sistema de conquistas como NFTs
///
/// Este módulo gerencia:
/// - Cunhagem de NFTs de conquistas
/// - Metadata e rarity
/// - Display padrão da Sui (para carteiras e exploradores)
/// - Controle de quem pode cunhar (MinterCap)
module domino::achievement_nft {
    // ==================== Imports ====================

    use std::string::{Self, String};
    use sui::url::{Self, Url};
    use sui::event;
    use sui::display;
    use sui::package;

    // ==================== Errors ====================

    /// Rarity inválida (deve ser 1-4)
    const E_INVALID_RARITY: u64 = 0;

    // ==================== Constants ====================

    /// Níveis de raridade
    const RARITY_COMMON: u8 = 1;
    const RARITY_RARE: u8 = 2;
    const RARITY_EPIC: u8 = 3;
    const RARITY_LEGENDARY: u8 = 4;

    // ==================== Structs ====================

    /// CONCEITO NOVO: One-Time-Witness (OTW)
    ///
    /// Um OTW é um tipo especial usado APENAS na função init.
    /// Características:
    /// - Nome DEVE ser o mesmo do módulo em UPPERCASE
    /// - DEVE ter apenas a ability `drop`
    /// - Só pode ser criado UMA VEZ (na função init)
    ///
    /// Usado para criar objetos únicos como Publisher e Display
    public struct ACHIEVEMENT_NFT has drop {}

    /// CONCEITO: NFT Struct
    ///
    /// Um NFT na Sui é simplesmente um objeto com `key` e `store`.
    ///
    /// Abilities:
    /// - key: Pode ser um objeto top-level (necessário para NFTs)
    /// - store: Pode ser transferido/vendido (necessário para NFTs)
    ///
    /// Campos importantes:
    /// - id: UID único do NFT
    /// - name, description, image_url: Metadata básica
    /// - achievement_type: Tipo de conquista ("first_win", "10_wins", etc)
    /// - rarity: 1=Common, 2=Rare, 3=Epic, 4=Legendary
    /// - earned_at: Timestamp de quando foi conquistado
    /// - game_id: ID do jogo onde foi conquistado (opcional)
    /// - player: Endereço do jogador que conquistou
    public struct AchievementNFT has key, store {
        id: UID,
        name: String,
        description: String,
        image_url: Url,
        achievement_type: String,
        rarity: u8,
        earned_at: u64,
        game_id: Option<ID>,
        player: address,
    }

    /// CONCEITO: Capability para cunhar NFTs
    ///
    /// Apenas quem possui este objeto pode cunhar novos NFTs.
    /// Normalmente é transferido para o backend do projeto.
    ///
    /// Abilities:
    /// - key: É um objeto
    /// - store: Pode ser transferido para outro endereço
    public struct MinterCap has key, store {
        id: UID,
    }

    /// Dados de configuração de uma conquista
    public struct AchievementConfig has store, drop {
        name: String,
        description: String,
        image_url: String,
        rarity: u8,
    }

    // ==================== Events ====================

    /// Evento emitido quando um NFT é cunhado
    public struct NFTMinted has copy, drop {
        nft_id: ID,
        recipient: address,
        achievement_type: String,
        rarity: u8,
        earned_at: u64,
    }

    /// Evento emitido quando um NFT é queimado (burned)
    public struct NFTBurned has copy, drop {
        nft_id: ID,
        achievement_type: String,
        burned_by: address,
    }

    // ==================== Init Function ====================

    /// CONCEITO NOVO: Função init com OTW
    ///
    /// Esta função recebe um OTW (One-Time-Witness) como primeiro parâmetro.
    /// O OTW é criado AUTOMATICAMENTE pela Sui quando o módulo é publicado.
    ///
    /// Usamos o OTW para:
    /// 1. Criar um Publisher (prova de que publicamos este módulo)
    /// 2. Criar um Display (configuração de como o NFT é mostrado)
    fun init(otw: ACHIEVEMENT_NFT, ctx: &mut TxContext) {
        let sender = tx_context::sender(ctx);

        // 1. Criar Publisher usando OTW
        // Publisher prova que você é o criador do módulo
        let publisher = package::claim(otw, ctx);

        // 2. Criar Display para os NFTs
        // CONCEITO: Display Standard
        //
        // Display é um objeto compartilhado que define como NFTs são mostrados
        // em carteiras, exploradores e marketplaces.
        //
        // Usa um sistema de templates com placeholders:
        // {name} = substitui pelo campo `name` do NFT
        // {description} = substitui pelo campo `description`
        // etc.
        let mut display = display::new<AchievementNFT>(&publisher, ctx);

        // Configurar campos do display
        display::add(&mut display, string::utf8(b"name"), string::utf8(b"{name}"));
        display::add(&mut display, string::utf8(b"description"), string::utf8(b"{description}"));
        display::add(&mut display, string::utf8(b"image_url"), string::utf8(b"{image_url}"));
        display::add(&mut display, string::utf8(b"project_url"), string::utf8(b"https://domino.game"));
        display::add(&mut display, string::utf8(b"creator"), string::utf8(b"Domino Game"));

        // Campos customizados (aparecem como atributos)
        display::add(&mut display, string::utf8(b"achievement_type"), string::utf8(b"{achievement_type}"));
        display::add(&mut display, string::utf8(b"rarity"), string::utf8(b"{rarity}"));

        // Atualizar display (necessário após adicionar campos)
        display::update_version(&mut display);

        // 3. Criar MinterCap e transferir para quem publicou
        let minter_cap = MinterCap {
            id: object::new(ctx),
        };

        // Transferir objetos
        transfer::public_transfer(publisher, sender);
        transfer::public_transfer(display, sender);
        transfer::public_transfer(minter_cap, sender);
    }

    // ==================== Public Functions ====================

    /// Cunha (mint) um novo NFT de conquista
    ///
    /// CONCEITO: Mint Pattern
    ///
    /// Para cunhar um NFT, você precisa:
    /// 1. Ter o MinterCap (prova de autorização)
    /// 2. Criar o objeto NFT
    /// 3. Transferir para o destinatário
    ///
    /// Note que o MinterCap é passado por referência (&MinterCap),
    /// então pode ser reutilizado infinitas vezes.
    public fun mint(
        _minter_cap: &MinterCap,  // Prova de autorização
        recipient: address,
        achievement_type: String,
        game_id: Option<ID>,
        earned_at: u64,
        ctx: &mut TxContext
    ) {
        // Obter configuração baseada no tipo
        let config = get_achievement_config(&achievement_type);

        // Validar rarity
        assert!(
            config.rarity >= RARITY_COMMON && config.rarity <= RARITY_LEGENDARY,
            E_INVALID_RARITY
        );

        // Criar o NFT
        let nft = AchievementNFT {
            id: object::new(ctx),
            name: config.name,
            description: config.description,
            image_url: url::new_unsafe_from_bytes(*string::as_bytes(&config.image_url)),
            achievement_type,
            rarity: config.rarity,
            earned_at,
            game_id,
            player: recipient,
        };

        let nft_id = object::id(&nft);

        // Emitir evento
        event::emit(NFTMinted {
            nft_id,
            recipient,
            achievement_type: nft.achievement_type,
            rarity: config.rarity,
            earned_at,
        });

        // Transferir NFT para o destinatário
        transfer::public_transfer(nft, recipient);
    }

    /// Queima (burn) um NFT
    ///
    /// CONCEITO: Ownership e Consuming
    ///
    /// Para destruir um NFT, você precisa TER o NFT (ownership).
    /// O parâmetro não é referência (&), é ownership move.
    /// Isso significa que o NFT é CONSUMIDO e deixa de existir.
    public fun burn(
        nft: AchievementNFT,
        ctx: &mut TxContext
    ) {
        let AchievementNFT {
            id,
            name: _,
            description: _,
            image_url: _,
            achievement_type,
            rarity: _,
            earned_at: _,
            game_id: _,
            player: _,
        } = nft;

        // Emitir evento antes de destruir
        event::emit(NFTBurned {
            nft_id: object::uid_to_inner(&id),
            achievement_type,
            burned_by: tx_context::sender(ctx),
        });

        // Destruir o UID (isso destrói o objeto)
        object::delete(id);
    }

    /// Transfere o MinterCap para outro endereço
    ///
    /// Útil para transferir controle de cunhagem
    public fun transfer_minter_cap(
        minter_cap: MinterCap,
        recipient: address,
    ) {
        transfer::public_transfer(minter_cap, recipient);
    }

    // ==================== View Functions ====================

    /// Retorna informações do NFT
    public fun get_nft_info(nft: &AchievementNFT): (String, String, u8, u64, address) {
        (
            nft.name,
            nft.achievement_type,
            nft.rarity,
            nft.earned_at,
            nft.player
        )
    }

    /// Retorna a URL da imagem
    public fun get_image_url(nft: &AchievementNFT): &Url {
        &nft.image_url
    }

    /// Retorna o tipo de conquista
    public fun get_achievement_type(nft: &AchievementNFT): &String {
        &nft.achievement_type
    }

    /// Retorna a raridade
    public fun get_rarity(nft: &AchievementNFT): u8 {
        nft.rarity
    }

    /// Retorna o game_id se houver
    public fun get_game_id(nft: &AchievementNFT): &Option<ID> {
        &nft.game_id
    }

    /// Converte rarity numérica para string
    public fun rarity_to_string(rarity: u8): String {
        if (rarity == RARITY_COMMON) {
            string::utf8(b"Common")
        } else if (rarity == RARITY_RARE) {
            string::utf8(b"Rare")
        } else if (rarity == RARITY_EPIC) {
            string::utf8(b"Epic")
        } else if (rarity == RARITY_LEGENDARY) {
            string::utf8(b"Legendary")
        } else {
            string::utf8(b"Unknown")
        }
    }

    // ==================== Internal Functions ====================

    /// Retorna configuração para cada tipo de conquista
    ///
    /// CONCEITO: String Matching
    ///
    /// Move não tem match expressions nativamente,
    /// então usamos if/else com string comparison.
    fun get_achievement_config(achievement_type: &String): AchievementConfig {
        let first_win = string::utf8(b"first_win");
        let ten_wins = string::utf8(b"ten_wins");
        let fifty_wins = string::utf8(b"fifty_wins");
        let hundred_wins = string::utf8(b"hundred_wins");
        let perfect_game = string::utf8(b"perfect_game");
        let speed_demon = string::utf8(b"speed_demon");
        let comeback_king = string::utf8(b"comeback_king");
        let domino_master = string::utf8(b"domino_master");

        if (achievement_type == &first_win) {
            AchievementConfig {
                name: string::utf8(b"First Victory"),
                description: string::utf8(b"Won your first game!"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/first_win.png"),
                rarity: RARITY_COMMON,
            }
        } else if (achievement_type == &ten_wins) {
            AchievementConfig {
                name: string::utf8(b"10 Victories"),
                description: string::utf8(b"Accumulated 10 victories"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/ten_wins.png"),
                rarity: RARITY_COMMON,
            }
        } else if (achievement_type == &fifty_wins) {
            AchievementConfig {
                name: string::utf8(b"50 Victories"),
                description: string::utf8(b"Accumulated 50 victories"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/fifty_wins.png"),
                rarity: RARITY_RARE,
            }
        } else if (achievement_type == &hundred_wins) {
            AchievementConfig {
                name: string::utf8(b"100 Victories"),
                description: string::utf8(b"Accumulated 100 victories"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/hundred_wins.png"),
                rarity: RARITY_EPIC,
            }
        } else if (achievement_type == &perfect_game) {
            AchievementConfig {
                name: string::utf8(b"Perfect Game"),
                description: string::utf8(b"Won without opponent scoring"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/perfect_game.png"),
                rarity: RARITY_EPIC,
            }
        } else if (achievement_type == &speed_demon) {
            AchievementConfig {
                name: string::utf8(b"Speed Demon"),
                description: string::utf8(b"Won a game in under 2 minutes"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/speed_demon.png"),
                rarity: RARITY_RARE,
            }
        } else if (achievement_type == &comeback_king) {
            AchievementConfig {
                name: string::utf8(b"Comeback King"),
                description: string::utf8(b"Won after being behind by 50+ points"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/comeback_king.png"),
                rarity: RARITY_EPIC,
            }
        } else if (achievement_type == &domino_master) {
            AchievementConfig {
                name: string::utf8(b"Domino Master"),
                description: string::utf8(b"Reached 1000 total victories"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/domino_master.png"),
                rarity: RARITY_LEGENDARY,
            }
        } else {
            // Default para tipos desconhecidos
            AchievementConfig {
                name: string::utf8(b"Unknown Achievement"),
                description: string::utf8(b"A mysterious achievement"),
                image_url: string::utf8(b"https://cdn.domino.game/nft/unknown.png"),
                rarity: RARITY_COMMON,
            }
        }
    }

    // ==================== Tests ====================

    #[test_only]
    use sui::test_scenario;

    #[test]
    fun test_mint_nft() {
        let admin = @0xAD;
        let player = @0xA;

        let mut scenario = test_scenario::begin(admin);

        // Init
        {
            init(ACHIEVEMENT_NFT {}, test_scenario::ctx(&mut scenario));
        };

        // Admin cunha NFT para player
        test_scenario::next_tx(&mut scenario, admin);
        {
            let minter_cap = test_scenario::take_from_sender<MinterCap>(&scenario);

            mint(
                &minter_cap,
                player,
                string::utf8(b"first_win"),
                option::none(),
                1000,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_to_sender(&scenario, minter_cap);
        };

        // Verificar que player recebeu o NFT
        test_scenario::next_tx(&mut scenario, player);
        {
            let nft = test_scenario::take_from_sender<AchievementNFT>(&scenario);

            let (name, achievement_type, rarity, earned_at, player_addr) = get_nft_info(&nft);

            assert!(name == string::utf8(b"First Victory"), 0);
            assert!(achievement_type == string::utf8(b"first_win"), 1);
            assert!(rarity == RARITY_COMMON, 2);
            assert!(earned_at == 1000, 3);
            assert!(player_addr == player, 4);

            test_scenario::return_to_sender(&scenario, nft);
        };

        test_scenario::end(scenario);
    }

    #[test]
    fun test_burn_nft() {
        let admin = @0xAD;
        let player = @0xA;

        let mut scenario = test_scenario::begin(admin);

        // Init e mint
        {
            init(ACHIEVEMENT_NFT {}, test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, admin);
        {
            let minter_cap = test_scenario::take_from_sender<MinterCap>(&scenario);

            mint(
                &minter_cap,
                player,
                string::utf8(b"first_win"),
                option::none(),
                1000,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_to_sender(&scenario, minter_cap);
        };

        // Player queima o NFT
        test_scenario::next_tx(&mut scenario, player);
        {
            let nft = test_scenario::take_from_sender<AchievementNFT>(&scenario);
            burn(nft, test_scenario::ctx(&mut scenario));
        };

        // Verificar que NFT não existe mais
        test_scenario::next_tx(&mut scenario, player);
        {
            assert!(!test_scenario::has_most_recent_for_sender<AchievementNFT>(&scenario), 0);
        };

        test_scenario::end(scenario);
    }

    #[test]
    fun test_rarity_levels() {
        let admin = @0xAD;
        let player = @0xA;

        let mut scenario = test_scenario::begin(admin);

        {
            init(ACHIEVEMENT_NFT {}, test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, admin);
        {
            let minter_cap = test_scenario::take_from_sender<MinterCap>(&scenario);

            // Common
            mint(&minter_cap, player, string::utf8(b"first_win"), option::none(), 1000, test_scenario::ctx(&mut scenario));

            test_scenario::return_to_sender(&scenario, minter_cap);
        };

        test_scenario::next_tx(&mut scenario, player);
        {
            let nft = test_scenario::take_from_sender<AchievementNFT>(&scenario);
            assert!(get_rarity(&nft) == RARITY_COMMON, 0);
            test_scenario::return_to_sender(&scenario, nft);
        };

        test_scenario::end(scenario);
    }

    #[test]
    fun test_rarity_to_string() {
        assert!(rarity_to_string(RARITY_COMMON) == string::utf8(b"Common"), 0);
        assert!(rarity_to_string(RARITY_RARE) == string::utf8(b"Rare"), 1);
        assert!(rarity_to_string(RARITY_EPIC) == string::utf8(b"Epic"), 2);
        assert!(rarity_to_string(RARITY_LEGENDARY) == string::utf8(b"Legendary"), 3);
    }
}
