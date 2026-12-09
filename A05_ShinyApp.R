# Investment Data Pipeline Shiny App
options(shiny.fullstacktrace = TRUE)

# Set the python to the environment variable
Sys.setenv(RETICULATE_PYTHON = "/usr/bin/python3")

# Load the libraries
library(shiny); library(bslib); library(dplyr)
library(ggplot2); library(lubridate); library(stringr)
library(forcats); library(tidyr); library(scales)
library(tibble); library(RSQLite); library(DBI)
library(waterfalls); library(dygraphs); library(treemapify)
library(reticulate); library(jsonlite); library(dotenv)

# Remove all in-memory objects
rm(list = ls())
load_dot_env(file = "/app/data/env/.env") 

# Define a new function to retrieve the data
load_data <- function() {
  out <- list(data_ready = FALSE)
  
  # Define a try catch block
  tryCatch({
    
    # Create the investment functions object
    source_python("/srv/shiny-server/investment-dashboard/A04_Functions.py")
    inv_func <- InvestmentFunctions(); out$inv_func <- inv_func
    
    # Evaluate if the github updater can be initialized
    tryCatch({
      source_python("/srv/shiny-server/investment-dashboard/B01_GithubUpdate.py")
      out$updater <- GithubUpdate()
    }, error = function(e) print(paste("Updater:", conditionMessage(e))))
    
    if (isTRUE(inv_func$db_ready)) {
      conn <- dbConnect(SQLite(), Sys.getenv("DB_PATH"))
      on.exit(dbDisconnect(conn), add = TRUE)
      out$overview <- dbReadTable(conn, "Portfolio_Overview") %>% mutate(Total_Value = as.numeric(Total_Value))
      out$basis <- dbReadTable(conn, "Symbol")
      out$trans <- dbReadTable(conn, "Transactions")
      out$metrics <- dbReadTable(conn, "Metrics") 
      out$sector_weights <- dbReadTable(conn, "Sector_Weights")
      out$asset_classes <- dbReadTable(conn, "Asset_Classes")
      
      out$tickers <- as.character(unlist(inv_func$get_tickers()))
      primary_sectors <- fromJSON(inv_func$primary_sector())
      out$tickers_in_sector <- primary_sectors$Primary_Sector %>%
        unlist() %>% as.character() %>% unique() %>% sort()
      out$inv_func <- inv_func
      out$data_ready <- TRUE
    }
  }, error = function(e) {
    # DB missing or empty - data_ready stays FALSE and everything stays empty 
    print(conditionMessage(e))
  })
  out
}

# Define a new function to get the newest sector / asset class weights
latest_weights <- function(df, upto) {
  df %>%
    filter(Date_ID <= upto) %>%
    group_by(Symbol_ID) %>%
    slice_max(Date_ID, n = 1, with_ties = FALSE) %>%
    ungroup()
}

# Make the UI for the shinyapp
ui <- page_navbar(
  title = "Stratis Capital",
  id = "navbarID", 
  theme = bs_theme(version = 5, bootswatch = "litera", primary = "#36454F", optional = "#36454F"),
  
  # Smooth fade + slide up whenever cards render
  header = tags$head(
    tags$style(HTML("
      .card {
        animation: cardBoot 0.65s cubic-bezier(0.16, 1, 0.3, 1) forwards;
      }
      @keyframes cardBoot {
        from { opacity: 0; transform: translateY(14px); }
        to   { opacity: 1; transform: translateY(0); }
      }
    "))),
  
  # Make a panel for the read me and basic information about the app
  nav_panel("Application Overview",
            div(class = "container-fluid pt-4 pb-0",
                
                h1("Stratis Capital Application Overview"),
                p(class = "lead",
                  "A personal investment tracking system that turns raw statements into structured, queryable data, then layers portfolio and risk metrics on top. It replaces a brokerage's built-in reporting with a full, self-owned view of how my holdings are actually performing."),
                
                h3("The Python Pipeline"),
                p("The backend is four small scripts, each with one job. Together they take a monthly statement download and write finished metrics to a local SQLite database."),
                
                layout_columns(
                  col_widths = c(6, 6, 6, 6),
                  
                  card(card_header("A01 · Runner"),
                       p("The entry point. It runs the parser and analyzer in sequence, and if either fails it stops and prints the underlying error so bad data never flows downstream. Both stages log to a file so I can confirm a run finished cleanly.")),
                  card(card_header("A02 · Parser"),
                       p("Splits the statement's two stacked tables (holdings and transactions), cleans the columns, and keeps only buys, sells, and dividends (excluding VMFXX). Buys and dividends add to cost basis; sells subtract. Duplicate checks make re-running a month safe.")),
                  card(card_header("A03 · Analyzer"),
                       p("Calculates month-over-month return, unrealized gain/loss versus cost basis, dividend yield, and a rolling Sharpe ratio against the 3-month T-bill. Each holding is benchmarked to the S&P 500, and sector and asset-class weights are computed for the treemaps.")),
                  card(card_header("A04 · Shared Functions"),
                       p("The reusable logic: yfinance market data, Sharpe and geometric mean calculations, weight aggregation, and a buy/sell recommender that flags an ETF to trim or add when a sector drifts past a set threshold. This app calls it directly through reticulate."))
                ),
                
                h3("One Source of Truth"),
                p(class = "mb-0", "Everything funnels into a single SQLite database, the shared layer between the Python pipeline and this R Shiny app. No logic is duplicated across languages: both sides read from and write to the same place.")
            ),
            
            # Add an action button to run the python data pipeline
            div(style = "display: flex; align-items: flex-end; gap: 5px",
                div(style = "border: 2px solid #ddd; border-radius: 10px; padding: 15px", 
                    selectInput(inputId = "month", label = "Filtered Month (Default Current)", choices = "N/A")
                ),
                div(style = "border: 2px solid #ddd; border-radius: 10px; padding: 15px", 
                    selectInput(inputId = "year", label = "Filtered Year (Default Current)", choices = "N/A")
                ),
            ),
            actionButton(inputId = "runner", class = "btn btn-primary", label = "Refresh Dashboard")
  ),
  
  # ---------------PORTFOLIO AT A GLANCE---------------
  nav_panel("Portfolio At-a-Glance",
            layout_sidebar(sidebar = sidebar(width = 285,
                                             
                                             # Add a header for the filters
                                             h2("Filters"),
                                             
                                             # Add the slider inputs for the number of top and bottom highlighted bars displayed
                                             radioButtons(inputId = "gl_filter", label = NULL, choices = c("All", "Gainers", "Losers"), inline = TRUE),
                                             helpText("Note: Applies to the cost basis, weights, and waterfall charts."),
                                             
                                             h5("Dygraph-Only Filter"),
                                             radioButtons(inputId = "timeline", label = NULL, choices = c("6M", "YTD", "1YR", "All"), 
                                                          selected = "All", inline = TRUE),
                                             helpText("Note: Specifies the timeline displayed by the line chart"),
                                             checkboxInput(inputId = "remove_cost_basis", label = "Show Performance Only"),
                                             helpText("Note: Strips out cash you've added or removed, isolating investment gains / losses"),
                                             
                                             fillable = TRUE,
                                             h2("Overview"),
                                             p("This page provides an at-a-glance overview of the portfolio's current state and historical performance. It summarizes key metrics including total invested capital, unrealized gains and losses, portfolio growth over time, individual security weights, and the primary value drivers behind overall returns.")
            ), 
            
            # Create the 2x2 grid right here 
            uiOutput("dynamic_grid")
            ) 
  ),
  
  # ---------------METRICS DASHBOARD---------------
  nav_panel("Metrics Dashboard",
            layout_sidebar(sidebar = sidebar(width = 285,
                                             
                                             # Build out the filters section 
                                             h2("Filters"),
                                             selectizeInput(inputId = "tickers", label = "Select Holdings to Compare", choices = character(0), 
                                                            multiple = TRUE, options = list(placeholder = "Type to Search...", maxItems = 3)),
                                             
                                             h5("Line-Chart Only Filter"),
                                             selectizeInput(inputId = "line_chart", label = "Line Chart Holdings", choices = character(0),
                                                            multiple = TRUE, options = list(placeholder = "Type to Search...", maxItems = 3)),
                                             helpText("Note: If none selected, the chart will show your top 3 tickers"),
                                             
                                             # Build out the overview section
                                             h2("Overview"),
                                             p("This dashboard provides a detailed view of individual security performance and key portfolio metrics. It includes geometric monthly returns, dividend yields, rolling Sharpe ratios, and historical security values, allowing you to evaluate performance, income generation, and risk-adjusted returns at either the individual ticker or sector level.")),
                           uiOutput("metrics_grid")
            )
  ),
  
  # ---------------PORTFOLIO SECTOR WEIGHTS---------------
  nav_panel("Portfolio Sector Weights",
            layout_sidebar(sidebar = sidebar(width = 285,
                                             
                                             # Add a header for the filters
                                             h2("Filters"),
                                             
                                             # Add the filters to the sidebar
                                             radioButtons(inputId = "sell_or_buy", label = NULL, choices = c("Sell", "Buy"), inline = TRUE),
                                             conditionalPanel(condition = "input.sell_or_buy == 'Sell'",
                                                              selectInput(inputId = "ticker_to_sell", label = "Selected Ticker to Sell", choices = "N/A"),
                                                              sliderInput(inputId = "dollar_amount", label = "How Much to Sell ($)", value = 0,
                                                                          min = 0, max = 1)),
                                             
                                             conditionalPanel(condition = "input.sell_or_buy == 'Buy'",
                                                              selectInput(inputId = "ticker_to_buy", label = "Selected Ticker to Buy", choices = "N/A"),
                                                              sliderInput(inputId = "input_amount", label = "How much to Buy ($)", value = 0, min = 0, max = 10000)),
                                             helpText("Note: Non-equity holdings are excluded from sector weight analysis"),
                                             actionButton(inputId = "recommendation", label = "Best Sell or Buy"),
                                             
                                             # Add the overview section to the sidebar
                                             h2("Overview"),
                                             p("This treemap displays the weighted sector allocation of the portfolio, where each rectangle represents a sector and its size is proportional to the portfolio's total exposure to that sector across all held ETFs. Sector weights are calculated by blending each ETF's individual sector composition with its share of the total portfolio value.")),
                           
                           # Add the chart component
                           card(card_header("Portfolio Sector Exposure"),
                                plotOutput("sector_treemap"))
            )
  ),
  
  # ---------------ASSET CLASS WEIGHTS---------------
  nav_panel("Asset Class Weights",
            layout_sidebar(sidebar = sidebar(width = 285,
                                             
                                             # Add a header for the filters section
                                             h2("Filters"),
                                             
                                             # Add the flters for this chart
                                             radioButtons(inputId = "asset_sell_buy", label = NULL, choices = c("Sell", "Buy"), inline = TRUE),
                                             conditionalPanel(condition = "input.asset_sell_buy == 'Sell'",
                                                              selectInput(inputId = "asset_sell", label = "Selected Ticker to Sell", choices = "N/A"),
                                                              sliderInput(inputId = "asset_dollar", label = "How Much to Sell ($)", value = 0, min = 0, max = 1)),
                                             conditionalPanel(condition = "input.asset_sell_buy == 'Buy'",
                                                              selectInput(inputId = "asset_buy", label = "Select a Ticker to Buy", choices = "N/A"),
                                                              sliderInput(inputId = "asset_dollar_buy", label = "How Much to Buy ($)", value = 0, min = 0, max = 10000)),
                                             helpText("Note: Non-equity holdings are included in the asset weight analysis"),
                                             actionButton(inputId = "asset_recommendation", label = "Best Sell or Buy"),
                                             
                                             # Now, we are going to add the overview section to this page
                                             h2("Overview"),
                                             p("The asset class treemap breaks down portfolio allocation across major investment categories, with each rectangle sized proportionally to its portfolio weight. This makes it easy to spot concentration risk and assess diversification at a glance — without digging into the numbers.")),
                           
                           # Now, we are going to add a card header for the chart
                           card(card_header("Asset Class Exposure"),
                                plotOutput("asset_treemap"))
            )
  ),
  
  # ---------------SETTINGS---------------
  nav_panel("Settings",
            
            # Add the UI components to this page
            fluidRow(column(6, textInput(inputId = "statement_path", label = "Statement Download Path",
                                         value = paste0(Sys.getenv("STATEMENT_PATH"), "/OfxDownload.csv"), placeholder = "/Users/yourname/Downloads/OfxDownload.csv", width = "100%")),
                     column(6, p("The full file path to your brokerage's statement export. This is the file the pipeline reads each time it runs — it gets overwritten by a fresh download each month."))),
            fluidRow(column(6, textInput(inputId = "db_path", label = "Database Path",
                                         value = Sys.getenv("DB_PATH"), width = "100%")),
                     column(6, p("Where your SQLite database lives. This is where all your parsed holdings, transactions, and calculated metrics get stored across every pipeline run."))),
            fluidRow(column(6, textInput(inputId = "log_path", label = "Log Path",
                                         value = Sys.getenv("LOG_PATH"), width = "100%")),
                     column(6, p("Where the pipeline writes its run logs. Check this file after a refresh to confirm the parser and analyzer completed cleanly, or to see the underlying error if a run failed."))),
            fluidRow(column(6, numericInput(inputId = "overweight_threshold", label = "Sector Overweight Threshold (%)",
                                            value = as.numeric(Sys.getenv("OVERWEIGHT")), min = 0, max = 100, width = "100%")),
                     column(6, p("How far a sector can drift above your target allocation before the buy/sell recommender flags it as overweight and suggests trimming."))),
            actionButton(inputId = "save_settings", class = "btn btn-primary", label = "Save Settings"),
            helpText("Note: Some changes may require restarting the app to take effect.")
  ),
) 

# Make the server for the shiny app that we need
server <- function(input, output, session) {
  
  # The VERY FIRST thing we are going to do is build the date ID
  date_id <- reactive({
    req(input$month, input$year)
    
    month_num <- match(input$month, month.name) 
    as.integer(paste0(input$year, sprintf("%02d", month_num)))
  })
  
  # Bumping this counter re-runs load_data(). It runs once on startup, then again after each pipeline run
  refresh <- reactiveVal(0)
  data <- reactive({
    refresh()
    load_data()
  })
  
  overview <- reactive(data()$overview)
  basis <- reactive(data()$basis)
  trans <- reactive(data()$trans)
  metrics <- reactive(data()$metrics)
  sector_weights <- reactive(data()$sector_weights)
  asset_classes <- reactive(data()$asset_classes)
  tickers <- reactive(data()$tickers)
  tickers_in_sector <- reactive(data()$tickers_in_sector)
  data_ready <- reactive(data()$data_ready)
  inv_func <- reactive(data()$inv_func)
  updater <- reactive(data()$updater)
  
  # Fill the dropdowns from the loaded data (keeps the user's current pick if it still exists)
  observe({
    req(data_ready())
    
    months <- month.name[sort(unique(as.integer(metrics()$Month)))]
    years <- sort(unique(metrics()$Year))
    cur_month <- isolate(input$month); cur_year <- isolate(input$year)
    default_date <- Sys.Date() %m-% months(1)
    
    updateSelectInput(session, "month", choices = months, selected = if (isTRUE(cur_month %in% months)) cur_month else month.name[month(default_date)])
    updateSelectInput(session, "year", choices = years, selected = if (isTRUE(as.character(cur_year) %in% as.character(years))) cur_year else year(default_date))
  })
  
  observe({
    req(data_ready())
    
    tick <- sort(tickers())
    updateSelectizeInput(session, "tickers", choices = tick, selected = isolate(input$tickers))
    updateSelectizeInput(session, "line_chart", choices = tick, selected = isolate(input$line_chart))
    for (id in c("ticker_to_sell", "ticker_to_buy", "asset_sell", "asset_buy")) {
      updateSelectInput(session, id, choices = tick, selected = isolate(input[[id]]))
    }
  })
  
  # For the validate / need function blocks
  month_loaded <- reactive({
    data_ready() && nrow(overview()) > 0 && date_id() %in% overview()$Date_ID
  })
  
  # Generate a window that welcomes the users and initializes the DB / parses the cost basis document if not exist
  observe({
    if (!isTRUE(data_ready())) {
      showModal(modalDialog(
        title = "Welcome to Stratis Capital!",
        "This appears to be your first time setting up the application. Please click the button below to start the initialization process, then you can use the app freely.",
        footer = actionButton("run_setup", "Get Started", class = "btn-primary"),
        easyClose = FALSE
      ))
    }})
  
  # Add a popup for the update
  observe({
    if (data_ready() && !isTRUE(updater()$update_run_today)) {
      if (isTRUE(updater()$run_daily())) {
        showModal(modalDialog(title = "Update Detected!", "We have detected an update. Please follow the proper procedures.",
                              easyClose = TRUE))
      }
    }
  })
  
  # Define the code for the action button (what occurs)
  observeEvent(input$run_setup, {
    inv_func()$initialize_db()
    inv_func()$parse_costbasis_pdf()
    refresh(refresh() + 1)          # re-run load_data() so data_ready flips to TRUE
    showModal(modalDialog(title = "Setup Complete!", "We have created your database and parsed your cost basis information", easyClose = TRUE))
  })
  
  # Write the code which is what the button will run when it is clicked on 
  observeEvent(input$runner, {
    id <- showNotification("Refreshing dashboard data...", duration = NULL, closeButton = FALSE)
    on.exit(removeNotification(id), add = TRUE)
    
    # Run the python file that initiates the data pipeline
    success <- tryCatch({
      py_run_file("/srv/shiny-server/investment-dashboard/A01_Runner.py")
      TRUE
    }, error = function(e) {
      FALSE
    })
    
    # Re-read the database so every chart picks up the new data
    if (success) refresh(refresh() + 1)
    
    # Evaluate if success equals true or false 
    if (success == TRUE) {
      showModal(modalDialog(title = "Success", "Data was successfully written to the database and the dashboard has been refreshed.", easyClose = TRUE))
    } else {
      showModal(modalDialog(title = "Failure", "Data was NOTT successfully written to the database", easyClose = TRUE))
    }
  })
  
  # Create the grid we need
  output$dynamic_grid <- renderUI({
    layout_columns(
      col_widths = c(6, 6, 6, 6),
      
      card(card_header("Cost Basis Analysis"),
           plotOutput("costbasis")),
      
      card(card_header("Portfolio Value Over Time"),
           dygraphOutput("dygraph")),
      card(card_header("Value Drivers (Waterfall)"),
           plotOutput("waterfall")),
      
      card(card_header("Current Portfolio Weights"),
           plotOutput("weights"))
    )
  })
  
  # Make a reactive value that is used by all charts on the portfolio-at-a-glance page
  gl_keep <- reactive({
    req(month_loaded())
    if (input$gl_filter == "All") return(NULL)
    
    gl <- metrics() %>% filter(Date_ID == date_id(), !is.na(Gain_Loss))
    gl <- if (input$gl_filter == "Gainers") filter(gl, Gain_Loss > 0) else filter(gl, Gain_Loss < 0)
    gl$Symbol_ID
  })
  
  # ----------COST BASIS PLOT----------
  costbasis_plot <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    
    # Set the variable we are going to use to filter
    keep <- gl_keep() 
    
    basis_highlight <- basis() %>%
      mutate(Updated_Cost_Basis = as.numeric(str_remove_all(Updated_Cost_Basis, "[$,]"))) %>%
      filter(is.null(keep) | Symbol_ID %in% keep) %>%
      arrange(desc(Updated_Cost_Basis)) %>%
      mutate(Highlight = case_when(row_number() <= 3 ~ paste("Top 3"), row_number() > n() - 3 ~ paste("Bottom 3"), TRUE ~ "Other"))
    
    ggplot(data = basis_highlight) +
      geom_col(aes(x = reorder(Symbol_ID, -Updated_Cost_Basis), y = Updated_Cost_Basis,
                   fill = Highlight)) +
      scale_fill_manual(values = setNames(c("darkblue", "darkorange", "grey70"),
                                          c(paste("Top 3"), paste("Bottom 3"), "Other"))) + 
      scale_y_continuous(labels = scales::dollar, expand = expansion(mult = c(0, 0.1))) +
      labs(x = NULL, y = "Cost Basis") +
      theme_minimal() +
      theme(panel.grid.minor = element_blank(), panel.grid.major.x = element_blank(),
            legend.position = "none", text = element_text(size = 14))
  })
  
  output$costbasis <- renderPlot({costbasis_plot()})
  
  # ----------DYGRAPH PORTFOLIO VALUE----------
  dygraph_plot <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 2, "No data to display yet. Database must have at least 2 months of data."))
    
    if (length(month(Sys.Date()) - 1) == 1) {
      pattern = "^\\d{1}"
    } else {
      pattern = "^\\d{2}"
    }
    
    if (input$remove_cost_basis) {
      true_value <- inv_func()$true_portfolio_value() 
      total_val_data_df <- fromJSON(true_value)
      
      total_val_data_df <- total_val_data_df %>%
        filter(Date_ID <= date_id())
      
      first_id <- as.integer(min(total_val_data_df$Date_ID))
      start_ym <- c(first_id %/% 100, first_id %% 100)
      ts <- ts(total_val_data_df$True_Portfolio_Value, start = start_ym, frequency = 12)
      
    } else {
      total_val_data_df <- overview() %>%
        filter(Date_ID <= date_id()) %>%
        group_by(Date_ID) %>%
        summarise(Total_Port_Value = sum(as.numeric(Total_Value))) %>%
        ungroup()
      
      first_id <- as.integer(min(total_val_data_df$Date_ID))
      start_ym <- c(first_id %/% 100, first_id %% 100) # %/% returns the whole number and %% returns remainder
      ts <- ts(total_val_data_df$Total_Port_Value, start = start_ym, frequency = 12)
    }
    
    end_date   <- as.Date(paste0(date_id(), "01"), format = "%Y%m%d")
    first_date <- as.Date(paste0(min(total_val_data_df$Date_ID), "01"), format = "%Y%m%d")
    
    win_start <- switch(input$timeline, "6M"  = end_date %m-% months(5), "1Y"  = end_date %m-% months(11),
                        "YTD" = as.Date(paste0(year(end_date), "-01-01")), NULL)
    win <- if (is.null(win_start)) NULL else c(max(win_start, first_date), end_date)
    
    dygraph(ts) %>%
      dyRangeSelector(dateWindow = win) %>%
      dyAxis("y", label = "Total Portfolio Value", labelWidth = 20, axisLabelWidth = 80)
  })
  
  output$dygraph <- renderDygraph({dygraph_plot()})
  
  # ----------WATERFALL CHART----------
  waterfall_plot <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 2, "No data to display yet. Database must have at least 2 months of data."))
    
    # Set the variable we are going to use to filter
    keep <- gl_keep() 
    
    waterfall_data <- metrics() %>%
      filter(Date_ID == date_id()) %>%
      filter(!is.na(Gain_Loss)) %>%
      filter(is.null(keep) | Symbol_ID %in% keep) %>%
      arrange(desc(Gain_Loss)) %>%
      select(Symbol_ID, Gain_Loss)
    
    waterfall(waterfall_data, values = waterfall_data$Gain_Loss, labels = waterfall_data$Symbol_ID,
              calc_total = TRUE, total_axis_text = "Net G/L", fill_by_sign = TRUE, rect_border = NA) +
      scale_y_continuous(labels = scales::dollar) +
      labs(x = NULL, y = "Gain/Loss") +
      theme_minimal(base_size = 14) +
      theme(panel.grid.minor = element_blank(),
            text = element_text(size = 14))
  })
  
  output$waterfall <- renderPlot({waterfall_plot()})
  
  # ----------WEIGHTS BAR CHART----------
  weight <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    
    # Set the variable we are going to use to filter
    keep <- gl_keep() 
    
    weight_data <- overview() %>%
      filter(Date_ID == date_id()) %>%
      group_by(Symbol_ID) %>%
      summarise(Current_Value = sum(as.numeric(Total_Value))) %>%
      ungroup() %>%
      mutate(Total_Port_Value = sum(Current_Value),
             Weight = Current_Value / Total_Port_Value) %>%
      filter(is.null(keep) | Symbol_ID %in% keep) %>%
      arrange(desc(Weight)) %>%
      mutate(Highlight = case_when(row_number() <= 3 ~ paste("Top 3"), row_number() > n() - 3 ~ paste("Bottom 3"), TRUE ~ "Other"
      ))
    
    ggplot(data = weight_data) +
      geom_col(aes(x = reorder(Symbol_ID, -Weight), y = Weight, fill = Highlight)) +
      geom_text(aes(x = reorder(Symbol_ID, -Weight), y = Weight, 
                    label = round(Weight * 100, 2)), vjust = -0.5, size = 4.5) +
      scale_fill_manual(values = setNames(c("#5a189a", "#2ca25f", "grey70"),
                                          c(paste("Top 3"), paste("Bottom 3"), "Other"))) + 
      scale_y_continuous(labels = scales::percent) +
      labs(x = NULL, y = "Portfolio Weight") +
      theme_minimal(base_size = 14) +
      theme(legend.position = "none", text = element_text(size = 16),
            panel.grid.minor = element_blank(), panel.grid.major.x = element_blank())
  })
  
  output$weights <- renderPlot({weight()})
  
  # ----------METRICS DASHBOARD----------
  output$metrics_grid <- renderUI({
    layout_columns(
      col_widths = c(6, 6, 6, 6),
      
      card(card_header("Portfolio Monthly Returns"),
           plotOutput("monthlyreturn")),
      
      card(card_header("Security Value Over Time"),
           plotOutput("dividendyield")),
      
      card(card_header("Portfolio Dividend Yield"),
           plotOutput("divyield")),
      
      card(card_header("Rolling Sharpe Ratio"),
           plotOutput("sharperatio"))
    )
  })
  
  # Define a reactive block that selects the top 3 tickers in the portfolio and shows their distribution
  top3_tickers <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    
    # Use the user's selection if there is one, otherwise fall back to the top 3 by gain/loss
    selected <- input$line_chart
    if (length(selected) == 0) {
      selected <- metrics() %>%
        filter(Date_ID == date_id()) %>%
        mutate(Gain_Loss = as.numeric(Gain_Loss)) %>%
        slice_max(Gain_Loss, n = 3, with_ties = FALSE, na_rm = TRUE) %>%
        pull(Symbol_ID)
    }
    
    overview() %>%
      filter(Symbol_ID %in% selected, Date_ID <= date_id()) %>%
      mutate(Date_ID = as.Date(paste0(Date_ID, "01"), format = "%Y%m%d"))
  })
  
  # ----------MONTHLY RETURNS PLOT----------
  mreturn <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 3, "No data to display yet. Database must have at least 3 months of data."))
    
    # Filter the data to be used by the chart
    returns <- fromJSON(inv_func()$geometric_mean()) %>%
      filter(abs(Geo_Mean_Return) > 0.0001) %>%
      inner_join(overview() %>% filter(Date_ID == date_id()) %>% select(Symbol_ID), by = "Symbol_ID")
    
    if (length(input$tickers) > 0) returns <- returns %>% filter(Symbol_ID %in% input$tickers)
    returns <- returns %>%
      mutate(Color = ifelse(Geo_Mean_Return > 0, "#2ca25f", "#DC143C"),
             Symbol_ID = fct_reorder(as.character(Symbol_ID), Geo_Mean_Return, .desc = TRUE))
    
    # Get the S&P 500 return 
    sp500_return <- returns$SP500_Geo_Mean_Return[1]
    
    # Build the chart
    ggplot(data = returns) + 
      geom_point(aes(x = Symbol_ID, y = Geo_Mean_Return, color = Color), size = 4) +
      geom_hline(yintercept = 0, linetype = "solid", color = "black") + 
      geom_hline(yintercept = sp500_return, linetype = "dashed", color = "darkblue") + 
      annotate("text", x = Inf, y = sp500_return, label = "Geo. S&P 500 Return", hjust = 1.1, vjust = -0.5,) + 
      scale_color_identity() + 
      scale_y_continuous(labels = scales::percent) + 
      labs(x = NULL, y = "Geometric Return") +
      theme_minimal() + 
      theme(panel.grid.minor = element_blank(), panel.grid.major.x = element_blank(),
            text = element_text(size = 14), legend.position = "none")
  })
  
  output$monthlyreturn <- renderPlot({mreturn()})
  
  # ----------SECURITY VALUE OVER TIME-----------
  ticker_value <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 3, "No data to display yet. Database must have at least 3 months of data."))
    
    # Build the ggplot object
    ggplot(data = top3_tickers()) +
      geom_line(aes(x = Date_ID, y = Total_Value, group = Symbol_ID,
                    color = Symbol_ID)) +
      scale_x_date(date_labels = "%b %Y", date_breaks = "1 month") +
      scale_y_continuous(labels = scales::dollar) +
      scale_color_manual(values = c("#1B3A6B", "#E69F00", "#CC79A7")) + 
      labs(x = NULL, y = "Total Value") + 
      guides(color = guide_legend(nrow = 1)) +
      theme_minimal() + 
      theme(panel.grid.minor = element_blank(), panel.grid.major.x = element_blank(),
            text = element_text(size = 14), legend.position = "bottom", legend.title = element_blank())
  })
  
  output$dividendyield <- renderPlot({ticker_value()})
  
  # ----------DIVIDEND YIELD PER TICKER----------
  div_yield <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 3, "No data to display yet. Database must have at least 3 months of data."))
    
    # Filter the metrics table to be used by the chart
    metrics_filtered <- metrics() %>%
      filter(Date_ID == date_id()) %>%
      mutate(Dividend_Yield = as.numeric(Dividend_Yield)) %>%
      filter(!is.na(Dividend_Yield)) 
    if (length(input$tickers) > 0) metrics_filtered <- metrics_filtered %>% filter(Symbol_ID %in% input$tickers)
    
    # Build the ggplot object
    ggplot(data = metrics_filtered, aes(x = reorder(Symbol_ID, Dividend_Yield), y = Dividend_Yield)) +
      geom_segment(aes(xend = Symbol_ID, y = 0, yend = Dividend_Yield), color = "grey60", linewidth = 0.8) +
      geom_point(color = "darkblue", size = 3) +
      labs(x = NULL, y = "Dividend Yield") +
      theme_minimal() +
      theme(panel.grid.minor = element_blank(), panel.grid.major.x = element_blank(),
            text = element_text(size = 14))
  })
  
  output$divyield <- renderPlot({div_yield()})
  
  # ----------SHARPE RATIO PER TICKER----------
  sharpe_ratio <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    df <- overview(); months_available <- n_distinct(df$Date_ID[df$Date_ID <= date_id()])
    shiny::validate(shiny::need(months_available >= 3, "No data to display yet. Database must have at least 3 months of data."))
    
    # Filter the data object to be used by the chart
    metrics_filtered <- metrics() %>%
      filter(Date_ID == date_id()) %>%
      drop_na()
    if (length(input$tickers) > 0) metrics_filtered <- metrics_filtered %>% filter(Symbol_ID %in% input$tickers)
    
    # Build the ggplot object
    ggplot(data = metrics_filtered) + 
      geom_col(aes(x = reorder(Symbol_ID, -Sharpe_Ratio), y = Sharpe_Ratio, fill = Sharpe_Ratio)) +
      scale_fill_gradient2(low = "grey70", mid = "grey90", high = "darkblue", midpoint = 0, guide = "none") + 
      labs(x = NULL, y = "Sharpe Ratio") +
      theme_minimal() +
      theme(panel.grid.minor = element_blank(), panel.grid.major.x = element_blank(),
            text = element_text(size = 14))
  })
  
  output$sharperatio <- renderPlot({sharpe_ratio()})
  
  # ----------SECTOR WEIGHTS TREEMAP----------
  sector_weights_now <- reactive({
    req(data_ready(), nrow(sector_weights()) > 0)
    latest_weights(sector_weights(), date_id())
  })
  
  current_overview <- reactive({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    overview() %>%
      filter(Date_ID == date_id())
  })
  
  hypothetical_overview <- reactiveVal(tibble())
  observeEvent(list(date_id(), data()), {
    hypothetical_overview(current_overview())
  })
  
  observe({
    req(input$sell_or_buy)
    updated <- isolate(current_overview())  # always start fresh from real data
    
    if (input$sell_or_buy == "Sell") {
      req(input$ticker_to_sell)
      updated[updated$Symbol_ID == input$ticker_to_sell, "Total_Value"] <-
        as.numeric(updated[updated$Symbol_ID == input$ticker_to_sell, "Total_Value"]) - input$dollar_amount
      
    } else {
      req(input$ticker_to_buy)
      updated[updated$Symbol_ID == input$ticker_to_buy, "Total_Value"] <-
        as.numeric(updated[updated$Symbol_ID == input$ticker_to_buy, "Total_Value"]) + input$input_amount
    }
    
    hypothetical_overview(updated)
  })
  
  output$sector_treemap <- renderPlot({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    
    # Make the hypothetical overview object required
    req(hypothetical_overview())
    
    # Call the python function to get the updated weights
    hypo_weights <- fromJSON(inv_func()$get_portfolio_sector_weights(hypothetical_overview(), sector_weights_now()))
    
    # Alter the names of the sectors in the column
    hypo_weights <- hypo_weights %>%
      mutate(Sector = recode(Sector,
                             "technology" = "Technology", "basic_materials" = "Basic Materials",
                             "communication_services" = "Communication Services", "consumer_cyclical" = "Consumer Cyclical",
                             "consumer_defensive" = "Consumer Defensive", "energy" = "Energy",
                             "financial_services" = "Financial Services", "healthcare" = "Healthcare",
                             "industrials" = "Industrials", "realestate" = "Real Estate",
                             "utilities" = "Utilities")) %>%
      mutate(Text_Color = ifelse(Weight < median(Weight), "white", "black"))
    
    # Make the tree map of the sector weights
    ggplot(data = hypo_weights %>% arrange(desc(Weight))) +
      geom_treemap(aes(area = Weight, fill = Sector)) +
      geom_treemap_text(aes(area = Weight, label = paste0(Sector, "\n", round(Weight * 100, 1), "%"), 
                            colour = Text_Color), fontface = "bold") +
      scale_colour_identity() + 
      scale_fill_viridis_d(option = "mako") +
      theme(legend.position = "none")
  })
  
  # Add a way to dynamically change the amounts for buy and sell
  observe({
    
    # Require the input selected symbol for this code to run
    req(input$ticker_to_sell)
    req(data_ready())         
    
    # Filter the data down to the symbol
    latest_value <- overview() %>%
      filter(Symbol_ID == input$ticker_to_sell) %>%
      filter(Date_ID == date_id()) %>%
      pull(Total_Value)
    
    # Update the numeric input value based on the max 
    updateSliderInput(session, "dollar_amount", max = latest_value)
  })
  
  # Add what the action button does by calling the function
  recommendation_result <- reactiveVal(NULL)
  
  # Run the observe event function which calls the function
  observeEvent(input$recommendation, {
    
    # Same condition the charts use; nrow check covers the moment before the reactiveVal is filled
    if (!isTRUE(month_loaded()) || nrow(hypothetical_overview()) == 0) {
      showModal(modalDialog(title = "Recommended Trade", "Best ETF to Sell: Not Applicable", br(),
                            "Best ETF to Buy: Not Applicable", br(), br(), "Refresh the dashboard to load data for this month first.",
                            easyClose = TRUE))
      return()
    }
    
    tryCatch({
      hypo_weights_sector <- fromJSON(inv_func()$get_portfolio_sector_weights(hypothetical_overview(), sector_weights_now()))
      result_sector <- inv_func()$best_buy_sell(hypo_weights_sector, sector_weights(), asset_weights = NULL)
      
      showModal(modalDialog(
        title = "Recommended Trade", paste("Best ETF to Sell:", result_sector$Best_Sell), br(),
        paste("Best ETF to Buy:", result_sector$Best_Buy), easyClose = TRUE
      ))
      
    }, error = function(e) {
      showModal(modalDialog(title = "Error", conditionMessage(e), easyClose = TRUE))
    })
  })
  
  # ----------ASSET CLASS TREEMAP----------
  asset_classes_now <- reactive({
    req(data_ready(), nrow(asset_classes()) > 0)
    latest_weights(asset_classes(), date_id())
  })
  asset_overview <- reactiveVal(tibble()) # FILTERED VARIABLE USED ABOVE
  
  observe({
    req(input$asset_sell_buy)
    asset_updated <- current_overview()
    
    if (input$asset_sell_buy == "Sell") {
      asset_updated[asset_updated$Symbol_ID == input$asset_sell, "Total_Value"] <-
        as.numeric(asset_updated[asset_updated$Symbol_ID == input$asset_sell, "Total_Value"]) - input$asset_dollar
      
    } else {
      asset_updated[asset_updated$Symbol_ID == input$asset_buy, "Total_Value"] <-
        as.numeric(asset_updated[asset_updated$Symbol_ID == input$asset_buy, "Total_Value"]) + input$asset_dollar_buy
    }
    
    asset_overview(asset_updated)
  })
  
  output$asset_treemap <- renderPlot({
    shiny::validate(shiny::need(month_loaded(), "No data to display yet. Complete setup or refresh the dashboard to load your charts."))
    
    # Make the asset overview required
    req(asset_overview())
    
    # Get the hypothetical asset class weights
    hypo_classes <- fromJSON(inv_func()$get_portfolio_class_weights(asset_overview(), asset_classes_now()))
    
    # We need to rename the names of the sectors
    hypo_classes <- hypo_classes %>%
      mutate(Asset_Class = recode(Asset_Class, "Stock_Weight" = "Stock Weight", "Bond_Weight" = "Bond Weight",
                                  "Cash_Weight" = "Cash Weight", "Other_Weight" = "Other Weight")) %>%
      mutate(Text_Color = ifelse(Weight < mean(Weight), "white", "black"))
    
    # Make the treemap itself
    ggplot(data = hypo_classes %>% arrange(desc(Weight))) +
      geom_treemap(aes(area = Weight, fill = Asset_Class)) +
      geom_treemap_text(aes(area = Weight, label = paste0(Asset_Class, "\n", round(Weight * 100, 1), "%"),
                            colour = Text_Color), fontface = "bold") +
      scale_colour_identity() +
      scale_fill_viridis_d(option = "magma") +
      theme(legend.position = "none")
  })
  
  # Add a way to dynamically change the amounts for buy and sell
  observe({
    
    # Require the input selected symbol for this code to run
    req(input$asset_sell)
    req(data_ready())
    
    # Filter the data down to the symbol
    latest_value <- overview() %>%
      filter(Symbol_ID == input$asset_sell) %>%
      filter(Date_ID == date_id()) %>%
      pull(Total_Value)
    
    # Update the numeric input value based on the max 
    updateSliderInput(session, "asset_dollar", max = latest_value)
  })
  
  # Now, we are going to complete the recommendation button for the asset classes sector treemap
  observeEvent(input$asset_recommendation, {
    
    # Same condition the charts use; nrow check covers the moment before the reactiveVal is filled
    if (!isTRUE(month_loaded()) || nrow(asset_overview()) == 0) {
      showModal(modalDialog(title = "Recommended Trade", "Best ETF to Sell: Not Applicable", br(),
                            "Best ETF to Buy: Not Applicable", br(), br(), "Refresh the dashboard to load data for this month first.",
                            easyClose = TRUE))
      return()
    }
    
    # Calculate the hypothetical weights based on hypothetical overview
    tryCatch({
      hypo_weights_class <- fromJSON(inv_func()$get_portfolio_class_weights(asset_overview(), asset_classes_now()))
      result_class <- inv_func()$best_buy_sell(hypo_weights_class, sector_weights = NULL, asset_weights = asset_classes())
      
      showModal(modalDialog(title = "Recommended Trade", paste("Best ETF to Sell:", result_class$Best_Sell, " "),
                            br(), paste("Best ETF to Buy:", result_class$Best_Buy, " "),
                            easyClose = TRUE))
      
    }, error = function(e) {
      showModal(modalDialog(title = "Error", conditionMessage(e), easyClose = TRUE))
    })
  })
  
  # ---------------SETTINGS PAGE---------------
  observeEvent(input$save_settings, {
    
    # Open the environment variable file for MacOS and write in these values 
    env <- "/app/data/env/.env"
    new_vals <- c(OVERWEIGHT = as.character(input$overweight_threshold))
    
    # Read existing lines (empty vector if the file doesn't exist yet)
    lines <- if (file.exists(env)) readLines(env, warn = FALSE) else character(0)
    
    for (key in names(new_vals)) {
      new_line <- paste0(key, "=", new_vals[[key]])
      idx <- grep(paste0("^", key, "="), lines)
      
      if (length(idx) > 0) {
        lines[idx[1]] <- new_line
        if (length(idx) > 1) lines <- lines[-idx[-1]]   # only drop duplicates when they exist
      } else {
        lines <- c(lines, new_line)}
    }
    
    if (file.exists(env)) file.copy(env, paste0(env, ".bak"), overwrite = TRUE)
    writeLines(lines, env)
    showModal(modalDialog(title = "Saved", "Settings saved. Restart the app for changes to take effect.", easyClose = TRUE))
  })
}

shinyApp(ui, server)