module flexfuse_addr::subscription_management { 

    use std::signer;
    use std::vector;
    use std::string::{String};
    use aptos_std::table::{Self, Table};
    use aptos_std::event::{Self};
    use aptos_framework::account;
    use aptos_framework::coin;
    use aptos_framework::aptos_coin::AptosCoin;
    #[test_only]
    use std::string;
    #[test_only]
    use std::debug;
    #[test_only]
    use aptos_framework::timestamp;

    // Error handlers
    const E_NOT_INITIALIZED: u64 = 1;
    const E_UNAUTHORIZED: u64 = 2;
    const E_INVALID_SUBSCRIPTION: u64 = 3;
    const E_INSUFFICIENT_BALANCE: u64 = 4;
    const E_GROUP_NOT_FOUND: u64 = 5;
    const E_INVALID_AMOUNT: u64 = 6;
    const E_USER_NOT_IN_GROUP: u64 = 7;

    // Enum ---> 0: Monthly, 1: Quarterly, 2: HalfYearly, 3: Annually
    struct Frequency has copy, drop, store {
        value: u8
    }

    struct Subscription has store, copy, drop {
        id: u64,
        name: String,
        description: String,
        service_provider: address,
        base_amount: u64,
        start_time: u64,
        frequency: Frequency,
        active: bool
    }

    struct UserSubscription has store, drop {
        subscription_id: u64,
        next_payment_due: u64,
        amount: u64
    }

    struct Transaction has store, drop {
        sender: address,
        receiver: address,
        amount: u64,
        timestamp: u64
    }

    struct Group has store {
        id: u64,
        name: String,
        members: vector<address>,
        payments: Table<address, u64>,
        total_payments: u64,
        expenses: Table<address, vector<Transaction>>,
        active: bool
    }

    struct SubscriptionManager has key {
        subscriptions: Table<u64, Subscription>,
        user_subscriptions: Table<address, vector<UserSubscription>>,
        groups: Table<u64, Group>,
        transaction_logs: Table<address, vector<Transaction>>,
        subscription_counter: u64,
        group_counter: u64,
        
        subscription_created_events: event::EventHandle<SubscriptionCreatedEvent>,
        subscription_selected_events: event::EventHandle<SubscriptionSelectedEvent>,
        direct_payment_events: event::EventHandle<DirectPaymentEvent>,
        group_created_events: event::EventHandle<GroupCreatedEvent>,
        expense_added_events: event::EventHandle<ExpenseAddedEvent>
    }

    struct SubscriptionCreatedEvent has drop, store {
        subscription_id: u64,
        name: String,
        description: String,
        service_provider: address,
        base_amount: u64
    }

    struct SubscriptionSelectedEvent has drop, store {
        user: address,
        subscription_id: u64,
        amount: u64,
        next_payment_due: u64
    }

    struct DirectPaymentEvent has drop, store {
        sender: address,
        receiver: address,
        amount: u64,
        timestamp: u64
    }

    struct GroupCreatedEvent has drop, store {
        group_id: u64,
        name: String,
        members: vector<address>
    }

    struct ExpenseAddedEvent has drop, store {
        group_id: u64,
        user: address,
        amount: u64
    }

    public entry fun initialize(account: &signer) {
        let manager = SubscriptionManager {
            subscriptions: table::new(),
            user_subscriptions: table::new(),
            groups: table::new(),
            transaction_logs: table::new(),
            subscription_counter: 1,
            group_counter: 1,
            subscription_created_events: account::new_event_handle<SubscriptionCreatedEvent>(account),
            subscription_selected_events: account::new_event_handle<SubscriptionSelectedEvent>(account),
            direct_payment_events: account::new_event_handle<DirectPaymentEvent>(account),
            group_created_events: account::new_event_handle<GroupCreatedEvent>(account),
            expense_added_events: account::new_event_handle<ExpenseAddedEvent>(account),
        };
        move_to(account, manager);
    }
    
    public entry fun create_subscription(
        global: address,
        creator: &signer,
        name: String,
        description: String,
        base_amount: u64
    ) acquires SubscriptionManager {
        let creator_addr = signer::address_of(creator);
        let manager = borrow_global_mut<SubscriptionManager>(global);

        let subscription = Subscription {
            id: manager.subscription_counter,
            name,
            description,
            service_provider: creator_addr,
            base_amount,
            start_time: aptos_framework::timestamp::now_seconds(),
            frequency: Frequency { value: 0 },
            active: true
        };

        table::add(&mut manager.subscriptions, manager.subscription_counter, subscription);
        
        event::emit_event(&mut manager.subscription_created_events, 
            SubscriptionCreatedEvent {
                subscription_id: manager.subscription_counter,
                name, 
                description,
                service_provider: creator_addr,
                base_amount
            }
        );

        manager.subscription_counter = manager.subscription_counter + 1;
    }

    public entry fun select_subscription(
        global: address,
        user: &signer, 
        subscription_id: u64, 
        frequency: u8
    ) acquires SubscriptionManager {
        let user_addr = signer::address_of(user);
        let manager = borrow_global_mut<SubscriptionManager>(global);
        
        assert!(table::contains(&manager.subscriptions, subscription_id), E_INVALID_SUBSCRIPTION);
        
        let subscription = table::borrow(&manager.subscriptions, subscription_id);
        let amount = calculate_cost(subscription.base_amount, frequency);
        let next_payment_due = aptos_framework::timestamp::now_seconds() + get_interval(frequency);

        assert!(coin::balance<AptosCoin>(user_addr) >= amount, E_INSUFFICIENT_BALANCE);
        coin::transfer<AptosCoin>(user, subscription.service_provider, amount);

        let user_subscription = UserSubscription {
            subscription_id,
            next_payment_due,
            amount
        };

        if (!table::contains(&mut manager.user_subscriptions, user_addr)) {
            table::add(&mut manager.user_subscriptions, user_addr, vector::empty());
        };
        
        let user_subs = table::borrow_mut(&mut manager.user_subscriptions, user_addr);
        vector::push_back(user_subs, user_subscription);

        event::emit_event(&mut manager.subscription_selected_events,
            SubscriptionSelectedEvent {
                user: user_addr,
                subscription_id,
                amount,
                next_payment_due
            }
        );
    }

    fun calculate_cost(base_amount: u64, frequency: u8): u64 {
        if (frequency == 0) {
            base_amount
        } else if (frequency == 1) {
            base_amount * 3
        } else if (frequency == 2) {
            base_amount * 6
        } else if (frequency == 3) {
            base_amount * 12
        } else {
            0
        }
    }

    fun get_interval(frequency: u8): u64 {
        if (frequency == 0) {
            30 * 24 * 60 * 60
        } else if (frequency == 1) {
            90 * 24 * 60 * 60
        } else if (frequency == 2) {
            180 * 24 * 60 * 60
        } else if (frequency == 3) {
            365 * 24 * 60 * 60
        } else {
            0
        }
    }

    public entry fun create_group(
        global: address,
        creator: &signer, 
        name: String, 
        members: vector<address>
    ) acquires SubscriptionManager {
        let creator_addr = signer::address_of(creator);
        let manager = borrow_global_mut<SubscriptionManager>(global);

        let group = Group {
            id: manager.group_counter,
            name,
            members,
            payments: table::new(),
            total_payments: 0,
            expenses: table::new(),
            active: true
        };

        table::add(&mut manager.groups, manager.group_counter, group);

        event::emit_event(&mut manager.group_created_events,
            GroupCreatedEvent {
                group_id: manager.group_counter,
                name,
                members
            }
        );

        manager.group_counter = manager.group_counter + 1;
    }

    fun is_member_of_group(group: &Group, member_addr: address): bool {
        let i = 0;
        let len = vector::length(&group.members);
        while (i < len) {
            if (*vector::borrow(&group.members, i) == member_addr) {
                return true
            };
            i = i + 1;
        };
        false
    }

    public entry fun add_expense(
        global: address,
        user: &signer,
        group_id: u64,
        amount: u64
    ) acquires SubscriptionManager {
        let user_address = signer::address_of(user);
        let manager = borrow_global_mut<SubscriptionManager>(global);

        assert!(table::contains(&manager.groups, group_id), E_GROUP_NOT_FOUND);
        let group = table::borrow_mut(&mut manager.groups, group_id);
        
        assert!(is_member_of_group(group, user_address), E_USER_NOT_IN_GROUP);
        assert!(amount > 0, E_INVALID_AMOUNT);
        assert!(coin::balance<AptosCoin>(user_address) >= amount, E_INSUFFICIENT_BALANCE);

        // Create group address for expense tracking
        let group_address = @0x234; // This should be derived deterministically
        coin::transfer<AptosCoin>(user, group_address, amount);

        if (!table::contains(&mut group.payments, user_address)) {
            table::add(&mut group.payments, user_address, 0);
        };
        let user_payment = table::borrow_mut(&mut group.payments, user_address);
        *user_payment = *user_payment + amount;
        group.total_payments = group.total_payments + amount;

        let transaction = Transaction {
            sender: user_address,
            receiver: group_address,
            amount,
            timestamp: aptos_framework::timestamp::now_seconds()
        };

        if (!table::contains(&mut group.expenses, user_address)) {
            table::add(&mut group.expenses, user_address, vector::empty());
        };
        let user_expenses = table::borrow_mut(&mut group.expenses, user_address);
        vector::push_back(user_expenses, transaction);

        event::emit_event(
            &mut manager.expense_added_events,
            ExpenseAddedEvent {
                group_id,
                user: user_address,
                amount
            }
        );
    }



    #[view]
    public fun view_all_subscriptions(
        manager_addr: address
    ): (
        vector<u64>,
        vector<String>,
        vector<String>,
        vector<address>,
        vector<u64>,
        vector<u64>,
        vector<u8>,
        vector<bool>
    ) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        let subscription_ids = vector::empty<u64>();
        let names = vector::empty<String>();
        let descriptions = vector::empty<String>();
        let service_providers = vector::empty<address>();
        let base_amounts = vector::empty<u64>();
        let start_times = vector::empty<u64>();
        let frequencies = vector::empty<u8>();
        let active_statuses = vector::empty<bool>();
        
        let i = 1;
        
        while (i < manager.subscription_counter) {
            if (table::contains(&manager.subscriptions, i)) {
                let subscription = table::borrow(&manager.subscriptions, i);
                
                vector::push_back(&mut subscription_ids, subscription.id);
                vector::push_back(&mut names, subscription.name);
                vector::push_back(&mut descriptions, subscription.description);
                vector::push_back(&mut service_providers, subscription.service_provider);
                vector::push_back(&mut base_amounts, subscription.base_amount);
                vector::push_back(&mut start_times, subscription.start_time);
                vector::push_back(&mut frequencies, subscription.frequency.value);
                vector::push_back(&mut active_statuses, subscription.active);
            };
            i = i + 1;
        };
        
        (
            subscription_ids,
            names,
            descriptions,
            service_providers,
            base_amounts,
            start_times,
            frequencies,
            active_statuses
        )
    }

    #[view]
    public fun view_subscription_by_id(
        manager_addr: address,
        subscription_id: u64
    ): (String, String, address, u64, u64, u8, bool) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        assert!(table::contains(&manager.subscriptions, subscription_id), E_INVALID_SUBSCRIPTION);
        
        let subscription = table::borrow(&manager.subscriptions, subscription_id);
        
        (
            subscription.name,
            subscription.description,
            subscription.service_provider,
            subscription.base_amount,
            subscription.start_time,
            subscription.frequency.value,
            subscription.active
        )
    }

    #[view]
    public fun view_user_subscriptions(
        manager_addr: address,
        user_addr: address
    ): (
        vector<u64>,
        vector<u64>,
        vector<u64>
    ) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        let subscription_ids = vector::empty<u64>();
        let next_payment_dues = vector::empty<u64>();
        let amounts = vector::empty<u64>();

        if (table::contains(&manager.user_subscriptions, user_addr)) {
            let user_subs = table::borrow(&manager.user_subscriptions, user_addr);
            let i = 0;
            let len = vector::length(user_subs);
            
            while (i < len) {
                let subscription = vector::borrow(user_subs, i);
                vector::push_back(&mut subscription_ids, subscription.subscription_id);
                vector::push_back(&mut next_payment_dues, subscription.next_payment_due);
                vector::push_back(&mut amounts, subscription.amount);
                i = i + 1;
            };
        };
        
        (subscription_ids, next_payment_dues, amounts)
    }

    #[view]
    public fun view_all_groups(
        manager_addr: address
    ): (
        vector<u64>,      // group_ids
        vector<String>,   // names
        vector<vector<address>>, // members lists
        vector<u64>,      // total_payments
        vector<bool>      // active statuses
    ) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        let group_ids = vector::empty<u64>();
        let names = vector::empty<String>();
        let members = vector::empty<vector<address>>();
        let total_payments = vector::empty<u64>();
        let active_statuses = vector::empty<bool>();
        
        let i = 1;
        while (i < manager.group_counter) {
            if (table::contains(&manager.groups, i)) {
                let group = table::borrow(&manager.groups, i);
                vector::push_back(&mut group_ids, group.id);
                vector::push_back(&mut names, group.name);
                vector::push_back(&mut members, group.members);
                vector::push_back(&mut total_payments, group.total_payments);
                vector::push_back(&mut active_statuses, group.active);
            };
            i = i + 1;
        };
        
        (group_ids, names, members, total_payments, active_statuses)
    }

    #[view]
    public fun view_groups_by_user(
        manager_addr: address,
        user_addr: address
    ): (
        vector<u64>,
        vector<String>,
        vector<vector<address>>,
        vector<u64>,
        vector<bool>
    ) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        let group_ids = vector::empty<u64>();
        let names = vector::empty<String>();
        let members = vector::empty<vector<address>>();
        let total_payments = vector::empty<u64>();
        let active_statuses = vector::empty<bool>();
        
        let i = 1;
        while (i < manager.group_counter) {
            if (table::contains(&manager.groups, i)) {
                let group = table::borrow(&manager.groups, i);
                let j = 0;
                let len = vector::length(&group.members);
                while (j < len) {
                    if (*vector::borrow(&group.members, j) == user_addr) {
                        vector::push_back(&mut group_ids, group.id);
                        vector::push_back(&mut names, group.name);
                        vector::push_back(&mut members, group.members);
                        vector::push_back(&mut total_payments, group.total_payments);
                        vector::push_back(&mut active_statuses, group.active);
                        break
                    };
                    j = j + 1;
                };
            };
            i = i + 1;
        };
        
        (group_ids, names, members, total_payments, active_statuses)
    }

    #[view]
    public fun view_group_by_id(
        manager_addr: address,
        group_id: u64
    ): (String, vector<address>, u64, bool) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        assert!(table::contains(&manager.groups, group_id), E_GROUP_NOT_FOUND);
        
        let group = table::borrow(&manager.groups, group_id);
        
        (
            group.name,
            group.members,
            group.total_payments,
            group.active
        )
    }

    #[view]
    public fun view_user_expenses(
        manager_addr: address,
        group_id: u64,
        user_addr: address
    ): (
        vector<address>,
        vector<address>,
        vector<u64>,
        vector<u64>
    ) acquires SubscriptionManager {
        let manager = borrow_global<SubscriptionManager>(manager_addr);
        
        assert!(table::contains(&manager.groups, group_id), E_GROUP_NOT_FOUND);
        
        let group = table::borrow(&manager.groups, group_id);
        
        let senders = vector::empty<address>();
        let receivers = vector::empty<address>();
        let amounts = vector::empty<u64>();
        let timestamps = vector::empty<u64>();
        
        // Check if the user has any expenses in this group
        if (table::contains(&group.expenses, user_addr)) {
            let user_expenses = table::borrow(&group.expenses, user_addr);
            
            let i = 0;
            let len = vector::length(user_expenses);
            
            while (i < len) {
                let expense = vector::borrow(user_expenses, i);
                
                vector::push_back(&mut senders, expense.sender);
                vector::push_back(&mut receivers, expense.receiver);
                vector::push_back(&mut amounts, expense.amount);
                vector::push_back(&mut timestamps, expense.timestamp);
                
                i = i + 1;
            };
        };
        
        (senders, receivers, amounts, timestamps)
    }



    ////////////////////////////////////////////////////////// TEST ////////////////////////////////////////////////////////////////
    #[test(provider = @0x123, user = @0x456, user2 = @0x789, aptos_framework = @aptos_framework)]
    fun test_view_functions(
        provider: signer,
        user: signer,
        user2: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        // Setup
        timestamp::set_time_has_started_for_testing(&aptos_framework);
        
        let provider_addr = signer::address_of(&provider);
        let user_addr = signer::address_of(&user);
        let user2_addr = signer::address_of(&user2);
        
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user_addr);
        account::create_account_for_test(user2_addr);

        let (burn_cap, mint_cap) = aptos_framework::aptos_coin::initialize_for_test(&aptos_framework);
        
        coin::register<AptosCoin>(&provider); 
        coin::register<AptosCoin>(&user);
        coin::register<AptosCoin>(&user2);
        
        let coins1 = coin::mint(10 * 100000000, &mint_cap);
        let coins2 = coin::mint(10 * 100000000, &mint_cap);
        coin::deposit(user_addr, coins1);
        coin::deposit(user2_addr, coins2);
        
        initialize(&provider);
        create_subscription( 
            provider_addr,
            &provider, 
            string::utf8(b"NetStar"), 
            string::utf8(b"It is an OTT platform."),
            100000000
        );

        debug::print(&b"=== Initial Balances ===");
        debug::print(&b"User1 balance before subscription: ");
        debug::print(&coin::balance<AptosCoin>(user_addr));
        debug::print(&b"User2 balance before subscription: ");
        debug::print(&coin::balance<AptosCoin>(user2_addr));
        debug::print(&b"Provider balance before subscription: ");
        debug::print(&coin::balance<AptosCoin>(provider_addr));

        let (name, description, service_provider, base_amount, _start_time, frequency, active) = 
            view_subscription_by_id(provider_addr, 1);
        
        debug::print(&b"=== Subscription Details ===");
        debug::print(&b"Name: ");
        debug::print(&name);
        debug::print(&b"Description: ");
        debug::print(&description);
        debug::print(&b"Base Amount: ");
        debug::print(&base_amount);
        
        select_subscription(provider_addr, &user, 1, 0);
        select_subscription(provider_addr, &user2, 1, 0);

        debug::print(&b"=== Final Balances ===");
        debug::print(&b"User1 balance after subscription: ");
        debug::print(&coin::balance<AptosCoin>(user_addr));
        debug::print(&b"User2 balance after subscription: ");
        debug::print(&coin::balance<AptosCoin>(user2_addr));
        debug::print(&b"Provider balance after subscription: ");
        debug::print(&coin::balance<AptosCoin>(provider_addr));

        let (sub_ids1, payment_dues1, amounts1) = view_user_subscriptions(provider_addr, user_addr);
        let (sub_ids2, payment_dues2, amounts2) = view_user_subscriptions(provider_addr, user2_addr);
        
        debug::print(&b"=== User Subscription Details ===");
        debug::print(&b"User1 subscriptions count: ");
        debug::print(&vector::length(&sub_ids1));
        debug::print(&b"User2 subscriptions count: ");
        debug::print(&vector::length(&sub_ids2));

        let (
            ids,
            names,
            descriptions,
            providers,
            amounts,
            start_times,
            frequencies,
            active_statuses
        ) = view_all_subscriptions(@0x123);

        debug::print(&b"=== Subscription Details ===");
        let i = 0;
        while (i < vector::length(&ids)) {
            debug::print(&b"Subscription ID: ");
            debug::print(vector::borrow(&ids, i));
            debug::print(&b"Name: ");
            debug::print(vector::borrow(&names, i));
            debug::print(&b"Description: ");
            debug::print(vector::borrow(&descriptions, i));
            debug::print(&b"Provider: ");
            debug::print(vector::borrow(&providers, i));
            debug::print(&b"Amount: ");
            debug::print(vector::borrow(&amounts, i));
            debug::print(&b"Start Time: ");
            debug::print(vector::borrow(&start_times, i));
            debug::print(&b"Frequency: ");
            debug::print(vector::borrow(&frequencies, i));
            debug::print(&b"Active: ");
            debug::print(vector::borrow(&active_statuses, i));
            debug::print(&b"---------------");
            i = i + 1;
        };
        
        assert!(*vector::borrow(&sub_ids1, 0) == 1, 1);
        assert!(*vector::borrow(&amounts1, 0) == 100000000, 2);
        assert!(*vector::borrow(&sub_ids2, 0) == 1, 3);
        assert!(*vector::borrow(&amounts2, 0) == 100000000, 4);
        assert!(name == string::utf8(b"NetStar"), 5);
        assert!(service_provider == provider_addr, 6);
        assert!(active == true, 7);
        
        assert!(coin::balance<AptosCoin>(provider_addr) == 200000000, 8);
        assert!(coin::balance<AptosCoin>(user_addr) == 900000000, 9);
        assert!(coin::balance<AptosCoin>(user2_addr) == 900000000, 10);

        let members = vector::empty<address>();
        vector::push_back(&mut members, user_addr);
        vector::push_back(&mut members, user2_addr);
        vector::push_back(&mut members, @0x234);
        vector::push_back(&mut members, @0x567);
        debug::print(&b"=== Group Creation Test ===");
        debug::print(&b"Creating group with members:");
        debug::print(&members);
        create_group(provider_addr, &provider, string::utf8(b"Friends Circle"), members);
        
        coin::destroy_burn_cap(burn_cap);
        coin::destroy_mint_cap(mint_cap);
    }

    #[test(provider = @0x123, user1 = @0x456, user2 = @0x789, aptos_framework = @aptos_framework)]
    fun test_group_views(
        provider: signer,
        user1: signer,
        user2: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        timestamp::set_time_has_started_for_testing(&aptos_framework);
        
        let provider_addr = signer::address_of(&provider);
        let user1_addr = signer::address_of(&user1);
        let user2_addr = signer::address_of(&user2);
        
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user1_addr);
        account::create_account_for_test(user2_addr);

        initialize(&provider);

        let members1 = vector::empty<address>();
        vector::push_back(&mut members1, user1_addr);
        vector::push_back(&mut members1, user2_addr);

        let members2 = vector::empty<address>();
        vector::push_back(&mut members2, user1_addr);

        create_group(provider_addr, &provider, string::utf8(b"Friends Cirlcle"), members1);
        create_group(provider_addr, &provider, string::utf8(b"NetStar Junkies"), members2);

        let (group_ids, names, members, payments, active) = view_all_groups(provider_addr);
        
        debug::print(&b"=== All Groups ===");
        debug::print(&b"Number of groups: ");
        debug::print(&vector::length(&group_ids));
        debug::print(&b"Group names: ");
        debug::print(&names);

        let (user_group_ids, user_names, _, _, _) = view_groups_by_user(provider_addr, user1_addr);
        
        debug::print(&b"=== User1's Groups ===");
        debug::print(&b"Number of groups: ");
        debug::print(&vector::length(&user_group_ids));
        debug::print(&b"Group names: ");
        debug::print(&user_names);

        let (name, group_members, total_payments, is_active) = view_group_by_id(provider_addr, 1);
        
        debug::print(&b"=== Group 1 Details ===");
        debug::print(&b"Name: ");
        debug::print(&name);
        debug::print(&b"Members: ");
        debug::print(&group_members);
        debug::print(&b"Active: ");
        debug::print(&is_active);

        assert!(vector::length(&group_ids) == 2, 1);
        assert!(vector::length(&user_group_ids) == 2, 2);
        assert!(name == string::utf8(b"Friends Cirlcle"), 3);
        assert!(vector::length(&group_members) == 2, 4);
    }

   #[test(provider = @0x123, user1 = @0x456, user2 = @0x789, group = @0x234, aptos_framework = @aptos_framework)]
    fun test_add_expense(
        provider: signer,
        user1: signer,
        user2: signer,
        group: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        // Setup test environment
        timestamp::set_time_has_started_for_testing(&aptos_framework);

        let provider_addr = signer::address_of(&provider);
        let user1_addr = signer::address_of(&user1);
        let user2_addr = signer::address_of(&user2);
        let group_addr = signer::address_of(&group);

        // Create accounts
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user1_addr);
        account::create_account_for_test(user2_addr);
        account::create_account_for_test(group_addr);

        // Initialize coins
        let (burn_cap, mint_cap) = aptos_framework::aptos_coin::initialize_for_test(&aptos_framework);

        // Register coin stores
        coin::register<AptosCoin>(&provider);
        coin::register<AptosCoin>(&user1);
        coin::register<AptosCoin>(&user2);
        coin::register<AptosCoin>(&group);

        // Mint and deposit initial coins
        let initial_amount = 10 * 100000000; // 10 APT
        let coins1 = coin::mint(initial_amount, &mint_cap);
        coin::deposit(user1_addr, coins1);

        // Initialize subscription manager
        initialize(&provider);

        // Create test group
        let members = vector::empty<address>();
        vector::push_back(&mut members, user1_addr);
        vector::push_back(&mut members, user2_addr);
        create_group(provider_addr, &provider, string::utf8(b"Test Group"), members);

        // Test adding an expense
        let expense_amount = 100000000; // 1 APT
        add_expense(provider_addr, &user1, 1, expense_amount);

        // Verify group data
        let manager = borrow_global<SubscriptionManager>(@0x123);
        let group = table::borrow(&manager.groups, 1);
        
        // Check total payments
        assert!(group.total_payments == expense_amount, 1);
        
        // Check user's payment record
        assert!(table::contains(&group.payments, user1_addr), 2);
        assert!(*table::borrow(&group.payments, user1_addr) == expense_amount, 3);
        
        // Verify user's remaining balance
        assert!(coin::balance<AptosCoin>(user1_addr) == initial_amount - expense_amount, 4);
        
        // Verify expense records
        assert!(table::contains(&group.expenses, user1_addr), 5);
        let user_expenses = table::borrow(&group.expenses, user1_addr);
        assert!(vector::length(user_expenses) == 1, 6);
        
        let expense = vector::borrow(user_expenses, 0);
        assert!(expense.sender == user1_addr, 7);
        assert!(expense.amount == expense_amount, 8);
        
        // Clean up test resources
        coin::destroy_burn_cap(burn_cap);
        coin::destroy_mint_cap(mint_cap);
    }

    #[test(provider = @0x123, user1 = @0x456, user2 = @0x789, group = @0x234, aptos_framework = @aptos_framework)]
    fun test_detailed_user_expenses(
        provider: signer,
        user1: signer,
        user2: signer,
        group: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        // Setup test environment
        timestamp::set_time_has_started_for_testing(&aptos_framework);

        let provider_addr = signer::address_of(&provider);
        let user1_addr = signer::address_of(&user1);
        let user2_addr = signer::address_of(&user2);
        let group_addr = signer::address_of(&group);

        // Create all required accounts
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user1_addr);
        account::create_account_for_test(user2_addr);
        account::create_account_for_test(group_addr);

        // Initialize and setup coins
        let (burn_cap, mint_cap) = aptos_framework::aptos_coin::initialize_for_test(&aptos_framework);

        // Register coin stores for all accounts
        coin::register<AptosCoin>(&provider);
        coin::register<AptosCoin>(&user1);
        coin::register<AptosCoin>(&user2);
        coin::register<AptosCoin>(&group);

        // Mint and distribute initial coins
        let coins1 = coin::mint(20 * 100000000, &mint_cap); // 20 APT for user1
        let coins2 = coin::mint(20 * 100000000, &mint_cap); // 20 APT for user2
        coin::deposit(user1_addr, coins1);
        coin::deposit(user2_addr, coins2);

        // Initialize subscription manager
        initialize(&provider);

        // Create a test group
        let members = vector::empty<address>();
        vector::push_back(&mut members, user1_addr);
        vector::push_back(&mut members, user2_addr);
        create_group(provider_addr, &provider, string::utf8(b"Test Group"), members);

        // Record initial balances
        let initial_balance1 = coin::balance<AptosCoin>(user1_addr);
        let initial_balance2 = coin::balance<AptosCoin>(user2_addr);

        // Add multiple expenses
        let expense1 = 100000000; // 1 APT
        let expense2 = 200000000; // 2 APT
        let expense3 = 50000000;  // 0.5 APT

        add_expense(provider_addr, &user1, 1, expense1);
        add_expense(provider_addr, &user2, 1, expense2);
        add_expense(provider_addr, &user1, 1, expense3);

        // Verify user1's expenses
        let (senders1, receivers1, amounts1, timestamps1) = view_user_expenses(provider_addr, 1, user1_addr);
        debug::print(&b"=== User1's Expense Details ===");
        debug::print(&b"Senders:");
        debug::print(&senders1);
        debug::print(&b"Receivers:");
        debug::print(&receivers1);
        debug::print(&b"Amounts:");
        debug::print(&amounts1);
        debug::print(&b"Timestamps:");
        debug::print(&timestamps1);

        
        // Check number of expenses for user1
        assert!(vector::length(&senders1) == 2, 1); // Should have 2 expenses
        
        // Verify expense amounts for user1
        assert!(*vector::borrow(&amounts1, 0) == expense1, 2);
        assert!(*vector::borrow(&amounts1, 1) == expense3, 3);
        
        // Verify senders for user1's expenses
        assert!(*vector::borrow(&senders1, 0) == user1_addr, 4);
        assert!(*vector::borrow(&senders1, 1) == user1_addr, 5);

        // Verify receivers for user1's expenses
        assert!(*vector::borrow(&receivers1, 0) == group_addr, 6);
        assert!(*vector::borrow(&receivers1, 1) == group_addr, 7);

        // Verify user2's expenses
        let (senders2, receivers2, amounts2, timestamps2) = view_user_expenses(provider_addr, 1, user2_addr);
        
        // Check number of expenses for user2
        assert!(vector::length(&senders2) == 1, 8); // Should have 1 expense
        
        // Verify expense amount for user2
        assert!(*vector::borrow(&amounts2, 0) == expense2, 9);
        
        // Verify sender for user2's expense
        assert!(*vector::borrow(&senders2, 0) == user2_addr, 10);

        // Verify receiver for user2's expense
        assert!(*vector::borrow(&receivers2, 0) == group_addr, 11);

        // Verify final balances
        assert!(coin::balance<AptosCoin>(user1_addr) == initial_balance1 - expense1 - expense3, 12);
        assert!(coin::balance<AptosCoin>(user2_addr) == initial_balance2 - expense2, 13);

        // Verify group's balance
        assert!(coin::balance<AptosCoin>(group_addr) == expense1 + expense2 + expense3, 14);

        // Clean up test resources
        coin::destroy_burn_cap(burn_cap);
        coin::destroy_mint_cap(mint_cap);
    }

    #[test(provider = @0x123, user = @0x456, group = @0x234, aptos_framework = @aptos_framework)]
    #[expected_failure(abort_code = 5)] // E_GROUP_NOT_FOUND
    fun test_add_expense_invalid_group(
        provider: signer,
        user: signer,
        group: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        timestamp::set_time_has_started_for_testing(&aptos_framework);
        
        let provider_addr = signer::address_of(&provider);
        let user_addr = signer::address_of(&user);
        let group_addr = signer::address_of(&group);
        
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user_addr);
        account::create_account_for_test(group_addr);
        
        let (burn_cap, mint_cap) = aptos_framework::aptos_coin::initialize_for_test(&aptos_framework);
        
        coin::register<AptosCoin>(&user);
        coin::register<AptosCoin>(&group);
        
        let coins = coin::mint(100000000, &mint_cap);
        coin::deposit(user_addr, coins);
        
        initialize(&provider);
        
        // Try to add expense to non-existent group
        add_expense(provider_addr, &user, 999, 100000000); // Should fail
        
        coin::destroy_burn_cap(burn_cap);
        coin::destroy_mint_cap(mint_cap);
    }

    #[test(provider = @0x123, user = @0x456, group = @0x234, aptos_framework = @aptos_framework)]
    #[expected_failure(abort_code = 4)] // E_INSUFFICIENT_BALANCE
    fun test_add_expense_insufficient_balance(
        provider: signer,
        user: signer,
        group: signer,
        aptos_framework: signer
    ) acquires SubscriptionManager {
        timestamp::set_time_has_started_for_testing(&aptos_framework);
        
        let provider_addr = signer::address_of(&provider);
        let user_addr = signer::address_of(&user);
        let group_addr = signer::address_of(&group);
        
        account::create_account_for_test(provider_addr);
        account::create_account_for_test(user_addr);
        account::create_account_for_test(group_addr);
        
        let (burn_cap, mint_cap) = aptos_framework::aptos_coin::initialize_for_test(&aptos_framework);
        
        coin::register<AptosCoin>(&user);
        coin::register<AptosCoin>(&group);
        
        let coins = coin::mint(100000000, &mint_cap); // 1 APT
        coin::deposit(user_addr, coins);
        
        initialize(&provider);
        
        let members = vector::empty<address>();
        vector::push_back(&mut members, user_addr);
        create_group(provider_addr, &provider, string::utf8(b"Test Group"), members);
        
        // Try to add expense larger than balance
        add_expense(provider_addr, &user, 1, 200000000); // Try to spend 2 APT, should fail
        
        coin::destroy_burn_cap(burn_cap);
        coin::destroy_mint_cap(mint_cap);
    }
}