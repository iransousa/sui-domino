/// GameRegistry - Registro central de todas as partidas de dominó
///
/// Este módulo gerencia:
/// - Criação de novas partidas
/// - Configuração de taxas do protocolo
/// - Rastreamento de estatísticas globais
module domino::game_registry {
    // ==================== Imports ====================

    use sui::table::{Self, Table};
    use sui::event;

    // ==================== Errors ====================

    /// Tentou definir uma taxa maior que o máximo permitido (10%)
    const E_FEE_TOO_HIGH: u64 = 0;

    // ==================== Structs ====================

    /// STRUCT 1: GameRegistry (Shared Object)
    ///
    /// Este é um "Shared Object" - significa que múltiplos usuários podem acessá-lo
    /// simultaneamente. Na Sui, shared objects são ideais para registros globais.
    ///
    /// Campos:
    /// - id: Identificador único do objeto (todo objeto na Sui tem um UID)
    /// - total_games: Contador total de jogos criados (estatística)
    /// - active_games: Tabela que mapeia game_id -> criador do jogo
    /// - protocol_fee_bps: Taxa do protocolo em basis points (250 = 2.5%)
    /// - treasury: Endereço que recebe as taxas do protocolo
    public struct GameRegistry has key {
        id: UID,
        total_games: u64,
        active_games: Table<address, u64>,  // creator_address -> game_count
        protocol_fee_bps: u64,
        treasury: address,
    }

    /// STRUCT 2: AdminCap (Capability Pattern)
    ///
    /// Este é um "Capability Object" - um padrão comum na Sui para controle de acesso.
    /// Quem possui este objeto pode executar funções administrativas.
    ///
    /// Abilities:
    /// - key: Pode ser armazenado como um objeto top-level
    /// - store: Pode ser transferido entre endereços
    ///
    /// IMPORTANTE: Ao contrário de Solidity onde você verifica msg.sender,
    /// na Sui você PASSA o capability como prova de autorização.
    public struct AdminCap has key, store {
        id: UID,
    }

    /// STRUCT 3: RegistryCreated (Event)
    ///
    /// Eventos na Sui são usados para comunicação off-chain.
    /// Seu backend pode escutar esses eventos e reagir a eles.
    ///
    /// Ability:
    /// - copy: Pode ser copiado
    /// - drop: Pode ser descartado (não precisa ser consumido)
    public struct RegistryCreated has copy, drop {
        registry_id: address,
        admin: address,
        initial_fee_bps: u64,
    }

    /// STRUCT 4: GameCreated (Event)
    ///
    /// Emitido quando um novo jogo é registrado
    public struct GameCreated has copy, drop {
        creator: address,
        game_number: u64,
        timestamp: u64,
    }

    /// STRUCT 5: FeeUpdated (Event)
    public struct FeeUpdated has copy, drop {
        old_fee_bps: u64,
        new_fee_bps: u64,
        updated_by: address,
    }

    // ==================== Init Function ====================

    /// Função de inicialização - Executada UMA VEZ quando o módulo é publicado
    ///
    /// CONCEITO IMPORTANTE: Na Sui, quando você publica um package, esta função
    /// é chamada automaticamente. É aqui que você cria os objetos iniciais.
    ///
    /// O que acontece aqui:
    /// 1. Cria o AdminCap e TRANSFERE para quem publicou (você)
    /// 2. Cria o GameRegistry e o torna COMPARTILHADO (shared object)
    /// 3. Emite evento de criação
    fun init(ctx: &mut TxContext) {
        // Pega o endereço de quem está publicando o contrato
        let admin = tx_context::sender(ctx);

        // Cria o capability de administrador
        let admin_cap = AdminCap {
            id: object::new(ctx),
        };

        // Cria o registry compartilhado
        let registry = GameRegistry {
            id: object::new(ctx),
            total_games: 0,
            active_games: table::new(ctx),
            protocol_fee_bps: 250,  // 2.5% inicial
            treasury: admin,
        };

        let registry_address = object::uid_to_address(&registry.id);

        // Emite evento
        event::emit(RegistryCreated {
            registry_id: registry_address,
            admin,
            initial_fee_bps: 250,
        });

        // IMPORTANTE: transfer::transfer = ownership para um endereço específico
        // Só o admin pode usar este AdminCap
        transfer::transfer(admin_cap, admin);

        // IMPORTANTE: transfer::share_object = torna o objeto acessível por todos
        // Qualquer um pode ler, mas modificações seguem as regras do módulo
        transfer::share_object(registry);
    }

    // ==================== Public Functions ====================

    /// Registra um novo jogo no sistema
    ///
    /// CONCEITO: Esta é uma função pública que pode ser chamada em PTBs
    /// (Programmable Transaction Blocks)
    ///
    /// Parâmetros:
    /// - registry: Referência mutável ao GameRegistry compartilhado
    /// - ctx: Contexto da transação (quem está chamando, etc)
    ///
    /// IMPORTANTE: Note que recebemos uma REFERÊNCIA (&mut) ao registry,
    /// não o objeto em si. Isso é típico para shared objects.
    public fun register_game(
        registry: &mut GameRegistry,
        ctx: &mut TxContext
    ) {
        let creator = tx_context::sender(ctx);

        // Incrementa contador do criador
        if (!table::contains(&registry.active_games, creator)) {
            table::add(&mut registry.active_games, creator, 0);
        };

        let game_count = table::borrow_mut(&mut registry.active_games, creator);
        *game_count = *game_count + 1;

        // Incrementa total global
        registry.total_games = registry.total_games + 1;

        // Emite evento
        event::emit(GameCreated {
            creator,
            game_number: registry.total_games,
            timestamp: tx_context::epoch(ctx),
        });
    }

    /// Atualiza a taxa do protocolo (apenas admin)
    ///
    /// CONCEITO: Capability Pattern em ação!
    /// Para chamar esta função, você PRECISA passar o AdminCap.
    /// Isso prova que você tem autorização.
    ///
    /// Note que recebemos uma REFERÊNCIA (&AdminCap), não consumimos o objeto.
    /// Isso permite reusar o capability em múltiplas transações.
    public fun set_protocol_fee(
        registry: &mut GameRegistry,
        _admin_cap: &AdminCap,  // O underscore indica que não usamos a variável
        new_fee_bps: u64,
        ctx: &mut TxContext
    ) {
        // Validação: máximo 10% (1000 basis points)
        assert!(new_fee_bps <= 1000, E_FEE_TOO_HIGH);

        let old_fee = registry.protocol_fee_bps;
        registry.protocol_fee_bps = new_fee_bps;

        event::emit(FeeUpdated {
            old_fee_bps: old_fee,
            new_fee_bps: new_fee_bps,
            updated_by: tx_context::sender(ctx),
        });
    }

    /// Atualiza o endereço do tesouro (apenas admin)
    public fun set_treasury(
        registry: &mut GameRegistry,
        _admin_cap: &AdminCap,
        new_treasury: address,
    ) {
        registry.treasury = new_treasury;
    }

    // ==================== View Functions ====================

    /// Retorna o total de jogos criados
    ///
    /// CONCEITO: Funções "view" na Sui recebem referências imutáveis (&)
    /// e não precisam da palavra-chave "entry" porque não modificam estado
    public fun get_total_games(registry: &GameRegistry): u64 {
        registry.total_games
    }

    /// Retorna a taxa do protocolo atual
    public fun get_protocol_fee_bps(registry: &GameRegistry): u64 {
        registry.protocol_fee_bps
    }

    /// Retorna endereço do tesouro
    public fun get_treasury(registry: &GameRegistry): address {
        registry.treasury
    }

    /// Retorna quantos jogos um criador já fez
    public fun get_creator_game_count(registry: &GameRegistry, creator: address): u64 {
        if (table::contains(&registry.active_games, creator)) {
            *table::borrow(&registry.active_games, creator)
        } else {
            0
        }
    }

    // ==================== Tests ====================

    #[test_only]
    use sui::test_scenario;

    #[test]
    fun test_init() {
        let admin = @0xAD;

        // Inicia cenário de teste
        let mut scenario = test_scenario::begin(admin);

        // Simula a função init
        {
            init(test_scenario::ctx(&mut scenario));
        };

        // Próximo bloco de transação
        test_scenario::next_tx(&mut scenario, admin);

        // Verifica que o AdminCap foi criado e transferido para admin
        {
            assert!(test_scenario::has_most_recent_for_sender<AdminCap>(&scenario), 0);
        };

        // Verifica que o GameRegistry foi compartilhado
        test_scenario::next_tx(&mut scenario, admin);
        {
            let registry = test_scenario::take_shared<GameRegistry>(&scenario);
            assert!(get_total_games(&registry) == 0, 1);
            assert!(get_protocol_fee_bps(&registry) == 250, 2);
            test_scenario::return_shared(registry);
        };

        test_scenario::end(scenario);
    }

    #[test]
    fun test_register_game() {
        let admin = @0xAD;
        let player = @0xB0B;

        let mut scenario = test_scenario::begin(admin);

        // Init
        {
            init(test_scenario::ctx(&mut scenario));
        };

        // Player registra um jogo
        test_scenario::next_tx(&mut scenario, player);
        {
            let mut registry = test_scenario::take_shared<GameRegistry>(&scenario);
            register_game(&mut registry, test_scenario::ctx(&mut scenario));
            assert!(get_total_games(&registry) == 1, 0);
            test_scenario::return_shared(registry);
        };

        test_scenario::end(scenario);
    }

    #[test]
    fun test_set_protocol_fee() {
        let admin = @0xAD;

        let mut scenario = test_scenario::begin(admin);

        // Init
        {
            init(test_scenario::ctx(&mut scenario));
        };

        // Admin atualiza a taxa
        test_scenario::next_tx(&mut scenario, admin);
        {
            let admin_cap = test_scenario::take_from_sender<AdminCap>(&scenario);
            let mut registry = test_scenario::take_shared<GameRegistry>(&scenario);

            set_protocol_fee(
                &mut registry,
                &admin_cap,
                500,  // 5%
                test_scenario::ctx(&mut scenario)
            );

            assert!(get_protocol_fee_bps(&registry) == 500, 0);

            test_scenario::return_to_sender(&scenario, admin_cap);
            test_scenario::return_shared(registry);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = E_FEE_TOO_HIGH)]
    fun test_set_fee_too_high() {
        let admin = @0xAD;

        let mut scenario = test_scenario::begin(admin);

        {
            init(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, admin);
        {
            let admin_cap = test_scenario::take_from_sender<AdminCap>(&scenario);
            let mut registry = test_scenario::take_shared<GameRegistry>(&scenario);

            // Tenta definir taxa maior que 10% - deve falhar
            set_protocol_fee(
                &mut registry,
                &admin_cap,
                1500,  // 15% - muito alto!
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_to_sender(&scenario, admin_cap);
            test_scenario::return_shared(registry);
        };

        test_scenario::end(scenario);
    }
}
