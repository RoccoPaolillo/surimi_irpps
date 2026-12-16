/**
* Name: surimi5km
* Author: LENOVO
*/

model surimi5km

global {
    file shape_file_grid <- shape_file("../includes/grid5km.shp");
    file shape_ports <- shape_file("../includes/harbs_df_sf.shp");
    file shape_sub_grid  <- shape_file("../includes/stecf_fulldata.shp");
    file price_file <- csv_file("../includes/month_mean_price.csv", ",", true);
    file energy_cost_file <- csv_file("../includes/gvl_energy_costs.csv", ",", true);
    

    // Correct Map Initialization
    map<string, map<string, list<int>>> id_grids_by_vessel <- [];
    map<string, float> mean_price_by_month <- [];
    map<string, float> grpest_perday_by_length  <- [
    "VL2440" :: 148.9093,
    "VL1824" :: 145.5460,
    "VL1218" :: 129.6214
];

	map<string, float> gamma_shape_by_length <- [
		"VL1218" :: 4.48,
		"VL1824" :: 4.35,
		"VL2440" :: 1.57 
	];
	
	map<string, float> gamma_scale_by_length <- [
		"VL1218" :: 7.75,
		"VL1824" :: 4.59,
		"VL2440" :: 18.9
	];
    
    list<string> months <- [
        "January","February","March","April","May","June",
        "July","August","September","October","November","December"
    ];
    map<string, map<string, float>> landing_m_by_cell_month <- [];
    int current_month_index <- 0;
    string current_month -> months[current_month_index];
    float current_mean_price -> mean_price_by_month[current_month];
    map<string, float> energy_cost_by_length <- [];
//    int days_in_month <- 30;
//    int day_of_month <- 0;
	int fishday_scenario <- 5;
	float beta <- 0.01;
	float beta_imitation <- 0.0;
	// exploration
    map<string, float> fuel_consumption_by_length <- [
    "VL1218" :: 3.19,
    "VL1824" :: 5.87,
    "VL2440" :: 12.15
	];
	float exploration_distance <- 5.0;
    int max_exploration_cells <- 20;
    float exploration_investment <- 0.5;
    
    geometry shape <- envelope(shape_file_grid);
    string scenario <- "baseline";

    init {
    	
 matrix price_data <- matrix(price_file);
loop i from: 0 to: (price_data.rows -1) {
	string month_name <- string(price_data[0,i]);
	float mean_price <- float(price_data[1,i]);
	mean_price_by_month[month_name] <- mean_price;
}

matrix energy_data <- matrix(energy_cost_file);

loop i from: 0 to: (energy_data.rows - 1) {
    string vessel_length <- string(energy_data[1,i]);
    float energy_cost <- float(energy_data[2,i]);
    energy_cost_by_length[vessel_length] <- energy_cost;
}
 
        // 1. Load Grid
create cell from: shape_file_grid with: [
    id :: string(read("id"))
];

        // 2. Load Sub-Grid Data
        create sub_grid from: shape_sub_grid with: [
            harbour_name       :: string(read("HARBOUR")),
            vessel_name        :: string(read("CFR")),
            vessel_length      :: string(read("VL")),
            vessel_gear        :: string(read("Gear")),
            vessel_origharbour :: string(read("HARBOUR")),
            id_grid            :: int(read("id_grid")),
            MONTH              :: string(read("MONTH")),
            fishday            :: int(read("fishdys")),
            landing			   :: float(read("lndng__")),
            landing_m          :: float(read("lndng_m"))
        ];
        
        loop s over: sub_grid {
    string gid <- string(s.id_grid);

    if !(landing_m_by_cell_month contains_key gid) {
        landing_m_by_cell_month[gid] <- [] as map<string, float>;
    }

    map<string, float> month_map <- landing_m_by_cell_month[gid];

    if !(month_map contains_key s.MONTH) {
        month_map[s.MONTH] <- s.landing_m;
    }


}
        
        
        list<int> unique_ids <- remove_duplicates(sub_grid collect each.id_grid);

		create harbour from: shape_ports with: [
			name :: string(read("HARBOUR"))
		];
    
        // Create Vessels
        list<string> unique_vessel_names <- remove_duplicates(sub_grid collect each.vessel_name);
        loop v over: unique_vessel_names {
            create vessel {
                name <- v;
                list<sub_grid> v_data_list <- sub_grid where (each.vessel_name = name);
                if !empty(v_data_list) {
                    sub_grid v_data <- first(v_data_list);
                    vlength <- v_data.vessel_length;
                    energy_cost_day <- 0 ; // energy_cost_by_length[vlength];
                    gear <- v_data.vessel_gear;
                    origin_port <- v_data.vessel_origharbour;
                    grpest_perday <- grpest_perday_by_length[vlength];
                //    write "vlength = " + vlength + " grpest_perday = " + grpest_perday;
                
                	// for the gamma distribution lnd_capacity
                	float shape_param <- gamma_shape_by_length[vlength];
                	float scale_param <- gamma_scale_by_length[vlength];
                	
                	lnd_capacity <- gamma_rnd(shape_param, scale_param); // * 100;

                    harbour home <- harbour first_with (each.name = origin_port);
                    if (home != nil) {
                        location <- home.location;
                    } else {
                        location <- (union(v_data_list collect each.shape)).location;
                    }
                }
                
            }
        }

        // 5. Build lookup map
        loop s over: sub_grid {
            if !(id_grids_by_vessel contains_key s.vessel_name) {
                id_grids_by_vessel[s.vessel_name] <- [] as map<string, list<int>>;
            }
            map<string, list<int>> month_map <- id_grids_by_vessel[s.vessel_name];
            if (!(month_map contains_key s.MONTH)) {
                month_map[s.MONTH] <- [] as list<int>;
            }
            month_map[s.MONTH] << s.id_grid;
        }
        
        // Explicitly initialize vessel data for the first month (January) right away
        do assign_vessel_monthly_data;
    }

    // Encapsulated action to ensure consistency between init and monthly transitions
    action assign_vessel_monthly_data {
        string target_month <- months[current_month_index];
                
        ask vessel {
        	
        	do reset_vessel_data;
        	
            map<string, list<int>> lookup <- id_grids_by_vessel[name];
            if (lookup != nil and lookup contains_key target_month) {
                list<int> ids <- lookup[target_month];
//                list<float> lnd <- lookup[target_month];
                if (!empty(ids)) {
                	list<sub_grid> my_month_data <- sub_grid where 
    ((each.vessel_name = name) and (each.MONTH = target_month));

if !empty(my_month_data) {
    current_id_grid <- my_month_data collect each.id_grid;
    current_landing <- my_month_data collect each.landing;
    current_fishday <- my_month_data collect each.fishday;
    landing_collected_monthly <- 0.0;
    energy_cost_monthly <- 0.0;
    current_grid_index <- 0;
    grp_done_for_month <- false;
} else {
    do reset_vessel_data;
} 

            } 
        }
    }
    
 if (scenario = "strategies") {

    ask vessel {

        list<int> known_ids <- remove_duplicates(
            current_id_grid +
            remembered_cells +
            imitation_cells +
            remembered_landing.keys +
            imitation_landing.keys
        );

        loop gid over: known_ids {

            string grid_key <- string(gid);

            if (landing_m_by_cell_month contains_key grid_key) {

                if (landing_m_by_cell_month[grid_key]
                    contains_key current_month) {

                    float empirical_landing <-
                        landing_m_by_cell_month[grid_key][current_month];

                    // Refresh personal memory
                    if (remembered_landing contains_key gid) {

                        remembered_landing[gid] <- empirical_landing;

                    } else if (imitation_landing contains_key gid) {

                        // Refresh social memory
                        imitation_landing[gid] <- empirical_landing;

                    } else {

                        // Initialize expected landing
                        remembered_landing[gid] <- empirical_landing;
                    }
                }
            }
        }
    }
}  
    
}



reflex move_vessels_daily {
	if (scenario = "baseline"){
     ask vessel {

        if (!empty(current_id_grid) and
            current_grid_index < length(current_id_grid)) {

            int next_id <- current_id_grid[current_grid_index];
            int next_fishday <- current_fishday[current_grid_index];

            cell target_cell <- cell first_with
                (int(each.id) = next_id);

            harbour home <- harbour first_with
                (each.name = origin_port);

            if (next_fishday <= 0) {

                // Skip grids without fishing days
                current_grid_index <- current_grid_index + 1;
                fishdays_in_current_grid <- 0;

            } else if (target_cell != nil and home != nil) {

                if (trip_phase = "departure") {

                    // Move from harbour to fishing grid
                    location <- target_cell.location;

                    // Collect daily share of observed landings
                    float catch_value <-
                        current_landing[current_grid_index]
                        / float(next_fishday);

                    landing_collected_monthly <-
                        landing_collected_monthly + catch_value;
                    revenue_cumulative <- revenue_cumulative + (catch_value * current_mean_price);

                    // Subtract landings from the grid
                    if (landing_m_by_cell_month contains_key string(next_id) and
                        landing_m_by_cell_month[string(next_id)] contains_key current_month) {

                        landing_m_by_cell_month[string(next_id)][current_month] <-
                            max([
                                0.0,
                                landing_m_by_cell_month[string(next_id)][current_month]
                                - catch_value
                            ]);
                    }

                    trip_phase <- "return";

                } else if (trip_phase = "return") {

                    // Return to origin harbour
                    location <- home.location;

                    // One fishing day completed
                    fishdays_in_current_grid <-
                        fishdays_in_current_grid + 1;

                    fishdays_completed <-
                        fishdays_completed + 1;
                        energy_cost_monthly <- energy_cost_monthly  + energy_cost_day;
						energy_cost_cumulative <- energy_cost_cumulative + energy_cost_day;

                    // Accumulate GRP for one fishing day
                    grp_cumulative <-
                        grp_cumulative + grpest_perday;

                    // Check whether all fishing days
                    // in this grid have been completed
                    if (fishdays_in_current_grid >= next_fishday) {

                        current_grid_index <-
                            current_grid_index + 1;

                        fishdays_in_current_grid <- 0;
                    }

                    trip_phase <- "departure";
                }
            }
        }

        // Monthly fishing activity completed
        if (current_grid_index >= length(current_id_grid)) {
            trip_phase <- "completed";
        }
    }
}
else {

 ask vessel {

        harbour home <- harbour first_with
            (each.name = origin_port);

        if (trip_phase = "departure") {

            // Identify the eligible cells
            list<int> eligible_ids <- remove_duplicates(
            	current_id_grid + remembered_cells + imitation_cells
            	);

            list<cell> eligible_cells <- cell where
                (eligible_ids contains int(each.id));

            if (!empty(eligible_cells) and home != nil) {

                // DISCRETE CHOICE MODEL

                // 1. Calculate systematic utilities
                list<float> utilities <- eligible_cells collect (
                	beta * (
                    	(remembered_landing contains_key int(each.id))
                    	? remembered_landing[int(each.id)]
                    	: (
                    		(imitation_landing contains_key int(each.id))
                    		? imitation_landing[int(each.id)]
                    		: each.current_landing_m
                    	))
                    	+ beta_imitation * (
                    		(imitation_gaps contains_key int(each.id))
                    		? imitation_gaps[int(each.id)]
                    		: 0.0
                    	)
                    	);

                // 2. Maximum utility for numerical stability
                float max_utility <- max(utilities);

                // 3. Exponentiate utilities
                list<float> weights <- utilities collect
                    exp(each - max_utility);

                // 4. Calculate choice probabilities
                float total_weight <- sum(weights);

                list<float> probabilities <- weights collect
                    (each / total_weight);

                // 5. Random selection based on probabilities
                float random_draw <- rnd(1.0);
                float cumulative_prob <- 0.0;

                int chosen_index <- length(eligible_cells) - 1;

                loop i from: 0 to: (length(eligible_cells) - 1) {

                    cumulative_prob <- cumulative_prob
                        + probabilities[i];

                    if (random_draw <= cumulative_prob) {

                        chosen_index <- i;

                        break;
                    }
                }

                // 6. Identify selected cell
                cell target_cell <- eligible_cells[chosen_index];

                // NEW: budget based on net revenue before this trip
                affordable_cells <- min([max_exploration_cells,
                    max([0, int(floor(net_revenue_cumulative / exploration_cost))])]);
                exploration_limit <- int(floor(exploration_investment * affordable_cells));
                explored_cells <- 0;
                exploration_cost_day <- 0.0;

//                float remaining_capacity <- lnd_capacity;
                float daily_catch <- 0.0;
                cell current_cell <- target_cell;
                list<cell> visited_cells <- [];
                last_best_cell_id <- -1;
                last_best_cell_catch <- -1.0;

                // Always fish the initial cell, even with zero exploration budget
                loop while: (current_cell != nil) {
                    location <- current_cell.location;
                    visited_cells << current_cell;
                    float catch_value <- min([lnd_capacity,
                        max([0.0, current_cell.current_landing_m])]);
                    int visited_id <- int(current_cell.id);
                    remembered_landing[visited_id] <- catch_value;
                    if (catch_value > last_best_cell_catch){
                    	last_best_cell_id <- visited_id;
                    	last_best_cell_catch <- catch_value;
                    }
                    daily_catch <- daily_catch + catch_value;
                    string next_id <- current_cell.id;
                    if (landing_m_by_cell_month contains_key next_id and
                        landing_m_by_cell_month[next_id] contains_key current_month) {
                        landing_m_by_cell_month[next_id][current_month] <- max([0.0,
                            landing_m_by_cell_month[next_id][current_month] - catch_value]);
                    }

                    // Explore only if capacity and budget remain
                    if (explored_cells >= exploration_limit) {
                        break;
                    }
                    list<cell> moore_neighbours <- cell where (
                        !(visited_cells contains each) and
                        abs(each.location.x - current_cell.location.x) <= 5001.0 and
                        abs(each.location.y - current_cell.location.y) <= 5001.0);
                    if (empty(moore_neighbours)) {
                        break;
                    }
                    current_cell <- one_of(moore_neighbours);
                    int discovered_id <- int(current_cell.id);
                    if (!(remembered_cells contains discovered_id)){
                    	remembered_cells << discovered_id;
                    }
                    explored_cells <- explored_cells + 1;
                    exploration_cost_day <- exploration_cost_day + exploration_cost;
                }
                landing_collected_monthly <- landing_collected_monthly + daily_catch;
                revenue_cumulative <- revenue_cumulative + daily_catch * current_mean_price;

                // Return during the following cycle
                trip_phase <- "return";

            } else {

                trip_phase <- "completed";
            }

        } else if (trip_phase = "return") {

            if (home != nil) {

                // Return to origin harbour
                location <- home.location;
                last_return_cycle <- cycle;

                // Complete one fishday, including actual exploration expenditure
                fishdays_completed <- fishdays_completed + 1;
                energy_cost_monthly <- energy_cost_monthly + energy_cost_day + exploration_cost_day;
                energy_cost_cumulative <- energy_cost_cumulative + energy_cost_day + exploration_cost_day;
                exploration_cost_day <- 0.0;

                // Accumulate daily GRP
                grp_cumulative <- grp_cumulative + grpest_perday;

                // Check monthly fishing effort
                if (fishdays_completed >= fishday_scenario) {

                    trip_phase <- "completed";

                } else {

                    trip_phase <- "departure";
                }
            }
        }
    }
}

}

reflex imitate_in_port when: (scenario = "strategies") {

    ask (vessel where (each.last_return_cycle = cycle)) {

        imitation_gaps <- [];

        if (beta_imitation > 0.0) {

            string my_name <- name;
            string my_port <- origin_port;
            point my_location <- location;

            list<vessel> peers <- vessel where (
                each.name != my_name and
                each.origin_port = my_port and
                each.location = my_location and
                each.trip_phase != "return" and
                each.last_return_cycle >= 0
            );

            float largest_difference <- 0.0;
            vessel best_peer <- nil;

            // Identify the most successful peer
            loop peer over: peers {

                float difference <-
                    peer.last_best_cell_catch
                    - last_best_cell_catch;

                if (difference > largest_difference) {

                    largest_difference <- difference;
                    best_peer <- peer;
                }
            }

            // Imitate only the most successful cell
            if (best_peer != nil) {

                int peer_cell_id <- best_peer.last_best_cell_id;

                if (!(imitation_cells contains peer_cell_id)) {

                    imitation_cells << peer_cell_id;
                }

                imitation_gaps[peer_cell_id] <-
                    largest_difference;

                imitation_landing[peer_cell_id] <-
                    best_peer.last_best_cell_catch;
            }
        }
    }
}


reflex update_monthly_data {

    bool change_month <- false;

    if (scenario = "baseline") {

        change_month <- all_match(vessel,
            empty(each.current_id_grid)
            or each.current_grid_index >= length(each.current_id_grid));

    } else {

        change_month <- all_match(vessel,
            each.trip_phase = "completed");
    }

    if (change_month) {

        if (current_month_index = length(months) - 1) {

            do pause;
            write "End of December reached. Simulation finished.";

        } else {

            current_month_index <- current_month_index + 1;
            do assign_vessel_monthly_data;

            if (scenario = "strategies") {

                ask vessel {

                    fishdays_completed <- 0;
                    current_grid_index <- 0;
                    trip_phase <- "departure";

                    harbour home <- harbour first_with
                        (each.name = origin_port);

                    if (home != nil) {
                        location <- home.location;
                    }
                }
            }
        }
    }
}




}



species cell {
    string id;
    rgb landing_color <- #white;

    float current_landing_m -> 
        (landing_m_by_cell_month contains_key id and
         landing_m_by_cell_month[id] contains_key current_month)
        ? landing_m_by_cell_month[id][current_month]
        : 0.0;

  aspect base {
        draw shape color: #blue border: #black;
  }
 

}

species sub_grid {
    string harbour_name; 
    string vessel_name; 
    string vessel_length;
    string vessel_gear; 
    string vessel_origharbour; 
    int id_grid; 
    string MONTH;
    int fishday;
    float landing;
    float  landing_m;
}

species harbour {
    string name;
    aspect base {
        draw circle(2500) color: #red border: #black;
        draw name at: location + {0, 3000} color: #black font: font(10, #bold);
    }
}

species vessel skills: [moving] {
    string name; 
    string vlength; 
    string gear; 
    string origin_port;
    list<int> current_id_grid <- [];
    list<int> remembered_cells <- [];
    map<int, float> remembered_landing <- [];
    list<float> current_landing <- [];
    int current_grid_index <- 0;
    list<int> current_fishday <- [];
    float grpest_perday <-  0.00 ;
    float grp_cumulative <- 0.0;
    float fuelcost_day <- 0.0; 
    bool grp_done_for_month <- false;
    float landing_collected_monthly <- 0;
    int fishdays_completed <- 0;
    string trip_phase <- "departure";
    float lnd_capacity <- 0.0;
    int fishdays_in_current_grid <- 0;
    float revenue_cumulative <- 0.0;
    float revenue_monthly -> landing_collected_monthly * current_mean_price;
    float energy_cost_day <- 0.0;
    float energy_cost_monthly <- 0.0;
    float energy_cost_cumulative <- 0.0;
    // NEW: vessel-specific exploration state
    int affordable_cells <- 0;
    int exploration_limit <- 0;
    int explored_cells <- 0;
    float exploration_cost_day <- 0.0;
    float net_revenue_monthly -> revenue_monthly - energy_cost_monthly;
    float net_revenue_cumulative -> revenue_cumulative - energy_cost_cumulative;
    list<int> imitation_cells <- [];
    map<int, float> imitation_landing <- [];
    map<int, float> imitation_gaps <- [];
    float last_trip_catch <- 0.0;
    int last_best_cell_id <- -1;
    float last_best_cell_catch <- -1.0;
    int last_return_cycle <- -1;
    float exploration_cost -> fuel_consumption_by_length[vlength] * exploration_distance;
    
    // Dynamic scale for drawing
    int vl -> (vlength = "VL1218") ? 1 : ((vlength = "VL1824") ? 2 : ((vlength = "VL2440") ? 3 : 1));
 
action reset_vessel_data {
    affordable_cells <- 0;
    exploration_limit <- 0;
    explored_cells <- 0;
    exploration_cost_day <- 0.0;
    current_id_grid <- [];
    current_landing <- [];
    current_grid_index <- 0;
    current_fishday <- [];
    landing_collected_monthly <- 0.0; 
    energy_cost_monthly <- 0.0;
    grp_done_for_month <- false;
    fishdays_in_current_grid <- 0;
    fishdays_completed <- 0;
    trip_phase <- "departure";
    
}

    aspect base {
        draw triangle(2000 * vl) color: #green border: #black rotate: 180;
    }
}

experiment surimi type: gui {
	
	parameter "Scenario" var: scenario
    among: ["baseline", "strategies"];
    
    parameter "Fishdays per month"
    var: fishday_scenario
    min: 1
    max: 30
    step: 1;
    
    parameter "Beta" var: beta
    min: 0.0
    max: 20.0
    step: 0.001;
    
    parameter "Beta imitation" var: beta_imitation
    min: 0
    max: 20
    step: 0.001;
    
    parameter "max_cell_exploration" var: max_exploration_cells
    min: 5
    max: 30
    step: 1;
	
    parameter "Exploration investment" var: exploration_investment
        min: 0.0 max: 1.0 step: 0.1;

    output {
        monitor "Current Month" value: current_month;
        
        monitor "Current beta" value: beta;

monitor "Total monthly catch"
    value: sum(vessel collect each.landing_collected_monthly);

monitor "Total landing capacity"
    value: sum(vessel collect each.lnd_capacity);

monitor "Depleted cells"
    value: length(cell where (each.current_landing_m <= 0));

       
        display surimi5km type: 2d {
            species cell aspect: base;
            species harbour aspect: base;
            species vessel aspect: base;
        }

//        display grp_plot {
//            chart "Average GRP by vessel length" type: series {
//                data "VL1218" value: mean((vessel where (each.vlength = "VL1218")) collect each.grp_cumulative);
//                data "VL1824" value: mean((vessel where (each.vlength = "VL1824")) collect each.grp_cumulative);
//                data "VL2440" value: mean((vessel where (each.vlength = "VL2440")) collect each.grp_cumulative);
//            }
//            }

display landing_availability_plot {

    chart "Total remaining landing availability" type: series {

        data "Available landing" value:
            sum(cell collect each.current_landing_m)
            color: #blue;
    }
}
         
       display landing_plot {
           chart "Landing monthly" type: series {
               data "VL1218" value: median((vessel where (each.vlength = "VL1218")) collect each.landing_collected_monthly);
               data "VL1824" value: median((vessel where (each.vlength = "VL1824")) collect each.landing_collected_monthly);
               data "VL2440" value: median((vessel where (each.vlength = "VL2440")) collect each.landing_collected_monthly);
           }
           }
           
      display revenue_plot {

    chart "Net revenue by vessel length" type: series {

        data "VL1218" value:
            median((vessel where
                (each.vlength = "VL1218"))
                collect each.net_revenue_cumulative);

        data "VL1824" value:
            median((vessel where
                (each.vlength = "VL1824"))
                collect each.net_revenue_cumulative);

        data "VL2440" value:
            median((vessel where
                (each.vlength = "VL2440"))
                collect each.net_revenue_cumulative);
    }
}
           
          
            
        } 
}