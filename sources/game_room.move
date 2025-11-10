/// GameRoom - Sala de jogo individual com pool de apostas
///
/// Este módulo gerencia:
/// - Entrada de jogadores com apostas em SUI
/// - Pool de prêmios
/// - Estados do jogo (waiting, playing, finished)
/// - Distribuição de prêmios para o vencedor
module domino::game_room {
    // ==================== Imports ====================

    use sui::coin::{Self, Coin};
    use sui::sui::SUI;
    use sui::balance::{Self, Balance};
    use sui::event;
    use sui::clock::{Self, Clock};
    use sui::vec_set::{Self, VecSet};

    // ==================== Errors ====================

    /// Tentou entrar em um jogo que já está cheio
    const E_GAME_FULL: u64 = 0;

    /// Jogador já está neste jogo
    const E_ALREADY_JOINED: u64 = 1;

    /// Valor da aposta está incorreto
    const E_INCORRECT_BET: u64 = 2;

    /// Não há jogadores suficientes para iniciar
    const E_NOT_ENOUGH_PLAYERS: u64 = 3;

    /// Jogo não está no estado correto para esta ação
    const E_INVALID_STATE: u64 = 4;

    /// Apenas o backend validator pode executar esta ação
    const E_UNAUTHORIZED: u64 = 5;

    /// O vencedor especificado não está no jogo
    const E_INVALID_WINNER: u64 = 6;

    // ==================== Constants ====================

    /// Estados do jogo
    const STATUS_WAITING: u8 = 0;
    const STATUS_PLAYING: u8 = 1;
    const STATUS_FINISHED: u8 = 2;

    // ==================== Structs ====================

    /// STRUCT 1: GameRoom (Shared Object)
    ///
    /// CONCEITOS NOVOS:
    /// 1. Balance<SUI> - Saldo de tokens SUI dentro do contrato
    /// 2. VecSet<address> - Set (conjunto) de endereços únicos
    /// 3. Option<T> - Pode conter um valor ou estar vazio (como Option no Rust)
    ///
    /// Este objeto representa uma sala de jogo individual onde:
    /// - Jogadores depositam suas apostas
    /// - As apostas ficam travadas em um Balance
    /// - Ao final, o vencedor recebe o prêmio
    ///
    /// Por que Shared Object?
    /// - Múltiplos jogadores precisam interagir com a mesma sala
    /// - Backend precisa finalizar o jogo
    public struct GameRoom has key {
        id: UID,
        creator: address,                  // Quem criou a sala
        bet_amount: u64,                   // Aposta em MIST (1 SUI = 10^9 MIST)
        max_players: u8,                   // Máximo de jogadores (2-4)
        players: VecSet<address>,          // Set de jogadores (sem duplicatas)
        prize_pool: Balance<SUI>,          // Pool de prêmios em SUI
        status: u8,                        // 0=waiting, 1=playing, 2=finished
        winner: Option<address>,           // Vencedor (none se ainda não terminou)
        started_at: Option<u64>,           // Timestamp de início
        finished_at: Option<u64>,          // Timestamp de fim
        backend_validator: address,        // Endereço autorizado a finalizar
    }

    // ==================== Events ====================

    /// Evento emitido quando uma sala é criada
    public struct RoomCreated has copy, drop {
        room_id: address,
        creator: address,
        bet_amount: u64,
        max_players: u8,
        timestamp: u64,
    }

    /// Evento emitido quando um jogador entra
    public struct PlayerJoined has copy, drop {
        room_id: address,
        player: address,
        players_count: u64,
        current_pool: u64,
        timestamp: u64,
    }

    /// Evento emitido quando o jogo começa
    public struct GameStarted has copy, drop {
        room_id: address,
        players: vector<address>,
        total_pool: u64,
        timestamp: u64,
    }

    /// Evento emitido quando o jogo termina
    public struct GameFinished has copy, drop {
        room_id: address,
        winner: address,
        prize_amount: u64,
        protocol_fee: u64,
        timestamp: u64,
    }

    // ==================== Public Functions ====================

    /// Cria uma nova sala de jogo
    ///
    /// CONCEITO NOVO: Trabalhando com Coin<SUI>
    ///
    /// Na Sui, tokens são representados como Coin<T> onde T é o tipo do token.
    /// Coin<SUI> é o token nativo da blockchain Sui.
    ///
    /// Fluxo:
    /// 1. Jogador passa um Coin<SUI> com o valor da aposta
    /// 2. Verificamos que o valor está correto
    /// 3. Convertemos o Coin em Balance (saldo interno)
    /// 4. Criamos a sala compartilhada
    ///
    /// IMPORTANTE: O Coin é CONSUMIDO (ownership move), não é uma referência!
    public fun create_room(
        bet_amount: u64,
        max_players: u8,
        payment: Coin<SUI>,           // Coin é consumido aqui!
        backend_validator: address,
        clock: &Clock,
        ctx: &mut TxContext
    ) {
        let creator = tx_context::sender(ctx);

        // Validações
        assert!(max_players >= 2 && max_players <= 4, E_INVALID_STATE);
        assert!(coin::value(&payment) == bet_amount, E_INCORRECT_BET);
        assert!(bet_amount > 0, E_INCORRECT_BET);

        // Criar set de jogadores e adicionar o criador
        let mut players = vec_set::empty();
        vec_set::insert(&mut players, creator);

        // Criar a sala
        let room = GameRoom {
            id: object::new(ctx),
            creator,
            bet_amount,
            max_players,
            players,
            prize_pool: coin::into_balance(payment),  // CONCEITO: Coin → Balance
            status: STATUS_WAITING,
            winner: option::none(),                   // CONCEITO: Option vazia
            started_at: option::none(),
            finished_at: option::none(),
            backend_validator,
        };

        let room_address = object::uid_to_address(&room.id);

        // Emitir evento
        event::emit(RoomCreated {
            room_id: room_address,
            creator,
            bet_amount,
            max_players,
            timestamp: clock::timestamp_ms(clock),
        });

        // Compartilhar a sala (qualquer um pode ver e entrar)
        transfer::share_object(room);
    }

    /// Jogador entra em uma sala existente
    ///
    /// CONCEITO: Interagindo com Shared Objects
    ///
    /// Quando você passa um shared object, você recebe uma referência mutável (&mut).
    /// Múltiplas transações podem tentar modificar o mesmo objeto simultaneamente,
    /// mas a blockchain garante que apenas uma transação por vez terá sucesso
    /// (consenso em ordem).
    public fun join_room(
        room: &mut GameRoom,
        payment: Coin<SUI>,
        clock: &Clock,
        ctx: &mut TxContext
    ) {
        let player = tx_context::sender(ctx);

        // Validações
        assert!(room.status == STATUS_WAITING, E_INVALID_STATE);
        assert!(vec_set::length(&room.players) < (room.max_players as u64), E_GAME_FULL);
        assert!(!vec_set::contains(&room.players, &player), E_ALREADY_JOINED);
        assert!(coin::value(&payment) == room.bet_amount, E_INCORRECT_BET);

        // Adicionar jogador ao set
        vec_set::insert(&mut room.players, player);

        // Adicionar aposta ao pool
        // CONCEITO: balance::join() combina dois balances
        balance::join(&mut room.prize_pool, coin::into_balance(payment));

        let room_address = object::uid_to_address(&room.id);

        // Emitir evento
        event::emit(PlayerJoined {
            room_id: room_address,
            player,
            players_count: vec_set::length(&room.players),
            current_pool: balance::value(&room.prize_pool),
            timestamp: clock::timestamp_ms(clock),
        });

        // Auto-start se atingir o máximo de jogadores
        if (vec_set::length(&room.players) == (room.max_players as u64)) {
            start_game_internal(room, clock);
        };
    }

    /// Inicia o jogo manualmente (quando há pelo menos 2 jogadores)
    ///
    /// Permite iniciar o jogo antes de completar max_players,
    /// desde que tenha no mínimo 2 jogadores.
    public fun start_game(
        room: &mut GameRoom,
        clock: &Clock,
    ) {
        assert!(room.status == STATUS_WAITING, E_INVALID_STATE);
        assert!(vec_set::length(&room.players) >= 2, E_NOT_ENOUGH_PLAYERS);

        start_game_internal(room, clock);
    }

    /// Finaliza o jogo e distribui prêmios
    ///
    /// CONCEITO: Apenas o backend_validator pode chamar
    /// Isso cria uma arquitetura híbrida:
    /// - Apostas e prêmios on-chain (seguro, transparente)
    /// - Gameplay off-chain (rápido, sem custo de gas)
    ///
    /// Fluxo:
    /// 1. Backend valida o jogo off-chain
    /// 2. Backend chama finish_game() com o vencedor
    /// 3. Contrato distribui os prêmios automaticamente
    public fun finish_game(
        room: &mut GameRoom,
        winner: address,
        protocol_fee_bps: u64,  // basis points (250 = 2.5%)
        treasury: address,
        clock: &Clock,
        ctx: &mut TxContext
    ) {
        // Apenas o backend validator autorizado pode finalizar
        assert!(tx_context::sender(ctx) == room.backend_validator, E_UNAUTHORIZED);
        assert!(room.status == STATUS_PLAYING, E_INVALID_STATE);
        assert!(vec_set::contains(&room.players, &winner), E_INVALID_WINNER);

        // Atualizar estado
        room.status = STATUS_FINISHED;
        room.winner = option::some(winner);
        room.finished_at = option::some(clock::timestamp_ms(clock));

        // Calcular taxa do protocolo e prêmio do vencedor
        let total_pool = balance::value(&room.prize_pool);
        let protocol_fee = (total_pool * protocol_fee_bps) / 10000;
        let winner_prize = total_pool - protocol_fee;

        // CONCEITO: balance::split() - divide um balance em dois
        // Extrai `winner_prize` do pool, deixando o resto (protocol_fee)
        let winner_balance = balance::split(&mut room.prize_pool, winner_prize);

        // CONCEITO: Converter Balance → Coin e transferir
        let winner_coin = coin::from_balance(winner_balance, ctx);
        transfer::public_transfer(winner_coin, winner);

        // Transferir taxa do protocolo para o tesouro
        if (protocol_fee > 0) {
            let fee_balance = balance::split(&mut room.prize_pool, protocol_fee);
            let fee_coin = coin::from_balance(fee_balance, ctx);
            transfer::public_transfer(fee_coin, treasury);
        };

        let room_address = object::uid_to_address(&room.id);

        // Emitir evento
        event::emit(GameFinished {
            room_id: room_address,
            winner,
            prize_amount: winner_prize,
            protocol_fee,
            timestamp: clock::timestamp_ms(clock),
        });
    }

    /// Cancela um jogo que está esperando e devolve as apostas
    ///
    /// Apenas o criador pode cancelar, e apenas se o jogo ainda não começou
    public fun cancel_game(
        room: &mut GameRoom,
        ctx: &mut TxContext
    ) {
        let caller = tx_context::sender(ctx);

        // Validações
        assert!(caller == room.creator, E_UNAUTHORIZED);
        assert!(room.status == STATUS_WAITING, E_INVALID_STATE);

        // Devolver apostas para cada jogador
        let players_vec = vec_set::into_keys(room.players);
        let players_count = vector::length(&players_vec);
        let mut i = 0;

        while (i < players_count) {
            let player_addr = *vector::borrow(&players_vec, i);

            // Extrair aposta do pool
            let refund_balance = balance::split(&mut room.prize_pool, room.bet_amount);
            let refund_coin = coin::from_balance(refund_balance, ctx);

            // Transferir de volta ao jogador
            transfer::public_transfer(refund_coin, player_addr);

            i = i + 1;
        };

        // Marcar como finalizado (cancelado)
        room.status = STATUS_FINISHED;
    }

    // ==================== Internal Functions ====================

    /// Função interna para iniciar o jogo
    fun start_game_internal(
        room: &mut GameRoom,
        clock: &Clock,
    ) {
        room.status = STATUS_PLAYING;
        room.started_at = option::some(clock::timestamp_ms(clock));

        let room_address = object::uid_to_address(&room.id);

        // Converter set para vector para o evento
        let players_copy = room.players;  // VecSet tem copy ability
        let players_vec = vec_set::into_keys(players_copy);

        event::emit(GameStarted {
            room_id: room_address,
            players: players_vec,
            total_pool: balance::value(&room.prize_pool),
            timestamp: clock::timestamp_ms(clock),
        });
    }

    // ==================== View Functions ====================

    /// Retorna o status atual do jogo
    public fun get_status(room: &GameRoom): u8 {
        room.status
    }

    /// Retorna quantos jogadores estão na sala
    public fun get_players_count(room: &GameRoom): u64 {
        vec_set::length(&room.players)
    }

    /// Retorna o valor total do pool de prêmios
    public fun get_prize_pool(room: &GameRoom): u64 {
        balance::value(&room.prize_pool)
    }

    /// Verifica se um endereço está no jogo
    public fun is_player(room: &GameRoom, player: address): bool {
        vec_set::contains(&room.players, &player)
    }

    /// Retorna o vencedor (se houver)
    public fun get_winner(room: &GameRoom): Option<address> {
        room.winner
    }

    /// Retorna informações básicas da sala
    public fun get_room_info(room: &GameRoom): (address, u64, u8, u8, u64) {
        (
            room.creator,
            room.bet_amount,
            room.max_players,
            room.status,
            vec_set::length(&room.players)
        )
    }

    // ==================== Tests ====================

    #[test_only]
    use sui::test_scenario;

    #[test]
    fun test_create_and_join_room() {
        let creator = @0xA;
        let player2 = @0xB;
        let backend = @0xC;

        let mut scenario = test_scenario::begin(creator);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        // Creator cria a sala
        {
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));
            create_room(
                1000,  // bet_amount
                2,     // max_players
                payment,
                backend,
                &clock,
                test_scenario::ctx(&mut scenario)
            );
        };

        // Player 2 entra
        test_scenario::next_tx(&mut scenario, player2);
        {
            let mut room = test_scenario::take_shared<GameRoom>(&scenario);
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));

            join_room(&mut room, payment, &clock, test_scenario::ctx(&mut scenario));

            // Verificar estado
            assert!(get_players_count(&room) == 2, 0);
            assert!(get_prize_pool(&room) == 2000, 1);
            assert!(get_status(&room) == STATUS_PLAYING, 2);  // Auto-started

            test_scenario::return_shared(room);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_finish_game() {
        let creator = @0xA;
        let player2 = @0xB;
        let backend = @0xC;
        let treasury = @0xD;

        let mut scenario = test_scenario::begin(creator);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        // Criar sala e adicionar 2 jogadores
        {
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));
            create_room(1000, 2, payment, backend, &clock, test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, player2);
        {
            let mut room = test_scenario::take_shared<GameRoom>(&scenario);
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));
            join_room(&mut room, payment, &clock, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(room);
        };

        // Backend finaliza o jogo
        test_scenario::next_tx(&mut scenario, backend);
        {
            let mut room = test_scenario::take_shared<GameRoom>(&scenario);

            finish_game(
                &mut room,
                creator,  // creator venceu
                250,      // 2.5% fee
                treasury,
                &clock,
                test_scenario::ctx(&mut scenario)
            );

            assert!(get_status(&room) == STATUS_FINISHED, 0);
            assert!(option::is_some(&get_winner(&room)), 1);

            test_scenario::return_shared(room);
        };

        // Verificar que o creator recebeu o prêmio
        test_scenario::next_tx(&mut scenario, creator);
        {
            // 2000 total - 2.5% = 1950
            let coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            assert!(coin::value(&coin) == 1950, 0);
            test_scenario::return_to_sender(&scenario, coin);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = E_ALREADY_JOINED)]
    fun test_cannot_join_twice() {
        let creator = @0xA;
        let backend = @0xC;

        let mut scenario = test_scenario::begin(creator);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        {
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));
            create_room(1000, 4, payment, backend, &clock, test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, creator);
        {
            let mut room = test_scenario::take_shared<GameRoom>(&scenario);
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));

            // Tentar entrar novamente - deve falhar
            join_room(&mut room, payment, &clock, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(room);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_cancel_game() {
        let creator = @0xA;
        let backend = @0xC;

        let mut scenario = test_scenario::begin(creator);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        {
            let payment = coin::mint_for_testing<SUI>(1000, test_scenario::ctx(&mut scenario));
            create_room(1000, 4, payment, backend, &clock, test_scenario::ctx(&mut scenario));
        };

        // Creator cancela o jogo
        test_scenario::next_tx(&mut scenario, creator);
        {
            let mut room = test_scenario::take_shared<GameRoom>(&scenario);
            cancel_game(&mut room, test_scenario::ctx(&mut scenario));
            assert!(get_status(&room) == STATUS_FINISHED, 0);
            test_scenario::return_shared(room);
        };

        // Verificar que creator recebeu o reembolso
        test_scenario::next_tx(&mut scenario, creator);
        {
            let coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            assert!(coin::value(&coin) == 1000, 0);
            test_scenario::return_to_sender(&scenario, coin);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
